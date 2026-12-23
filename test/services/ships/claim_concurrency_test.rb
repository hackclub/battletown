require "test_helper"
require_relative "../../support/ships_test_support"

# Reviewers pressing "Review next" at the same moment get different ships (Ships::Claim.next_for picks with FOR UPDATE SKIP LOCKED and claims in
# the same transaction). Real threads on real connections, so this commits and deletes what it made (the database cascades users to their ships).
class Ships::ClaimConcurrencyTest < ActiveSupport::TestCase
  include ShipsTestSupport

  self.use_transactional_tests = false

  REVIEWERS = 4

  setup do
    ActiveRecord::Base.connection_pool.disable_query_cache!
    @users = []
    @reviewers = Array.new(REVIEWERS) { |n| person("race-staff-#{n}") }
    @ships = Array.new(REVIEWERS + 1) do |n|
      teen = person("race-teen-#{n}")
      project = Project.create!(user: teen, name: "Race #{n}", kind: "game")
      insert_ship_sql!(raw_ship_values(teen, project, submitted_at: (10 - n).days.ago))
      Ship.where(project_id: project.id).sole
    end
  end

  teardown do
    ActiveRecord::Base.connection_pool.enable_query_cache!
    User.where(id: @users.map(&:id)).delete_all
  end

  def person(name) = User.create!(hca_uid: "ident!#{name}-#{SecureRandom.hex(3)}", display_name: name).tap { |user| @users << user }

  test "simultaneous Review next presses never hand two reviewers the same ship" do
    gate = Queue.new
    ready = Queue.new
    threads = @reviewers.map do |reviewer|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          gate.pop
          Ships::Claim.next_for(reviewer)&.id
        end
      end
    end
    REVIEWERS.times { Timeout.timeout(20) { ready.pop } }
    REVIEWERS.times { gate << true }
    picked = threads.map(&:value)

    assert_equal REVIEWERS, picked.compact.uniq.size, "every reviewer got a ship, and no ship twice: #{picked.inspect}"
    assert_equal @ships.first(REVIEWERS).map(&:id).sort, picked.sort, "the oldest ones"
    assert_equal @reviewers.map(&:id).sort, Ship.where(id: picked).pluck(:claimed_by_id).sort
  end
end
