require "test_helper"
require Rails.root.join("db/migrate/20261215140000_bring_archived_projects_back")

# The migration that ends archiving: archived projects become ordinary ones, and a player left with none active gets one. The status column stays, so
# the test builds the old state with update_columns (the model no longer reads status).
class BringArchivedProjectsBackTest < ActiveSupport::TestCase
  setup do
    @user = users(:onboarded)
    @user.projects.destroy_all
  end

  def project(name, age: 0)
    Project.create!(user: @user, name: name, created_at: age.days.ago, updated_at: age.days.ago)
  end

  def archive_raw(*projects)
    projects.each { |item| item.update_columns(status: "archived", active: false) }
  end

  def run_it = BringArchivedProjectsBack.bring_back(ActiveRecord::Base.connection)

  def statuses = @user.projects.order(:id).pluck(:name, :status, :active)

  test "a player whose only projects were archived ends with exactly one active, the one archived most recently" do
    old = project("Old", age: 5)
    newer = project("Newer", age: 3)
    archive_raw(old, newer)
    newer.update_columns(updated_at: 1.hour.ago) # archived last
    old.update_columns(updated_at: 1.day.ago)
    assert_equal [ 2, 1 ], run_it
    assert_equal [ [ "Old", "active", false ], [ "Newer", "active", true ] ], statuses
  end

  test "a player who already has an active project keeps it, and archived ones come back inactive" do
    keep = project("Keep", age: 4)
    gone = project("Gone", age: 1)
    archive_raw(gone)
    assert_predicate keep.reload, :active?
    assert_equal [ 1, 0 ], run_it
    assert_equal [ [ "Keep", "active", true ], [ "Gone", "active", false ] ], statuses
  end

  test "a player with projects but none flagged and none archived gets the newest by last change" do
    first = project("First", age: 6)
    second = project("Second", age: 2)
    [ first, second ].each { |item| item.update_columns(active: false) }
    assert_equal [ 0, 1 ], run_it
    assert_equal [ [ "First", "active", false ], [ "Second", "active", true ] ], statuses
  end

  test "nothing else changes: another player's projects and every other column are left alone, and a player with no project gets none" do
    other = users(:new_user)
    other.projects.destroy_all
    kept = Project.create!(user: other, name: "Theirs")
    before = kept.reload.attributes
    mine = project("Mine")
    archive_raw(mine)
    mine.update_columns(updated_at: Time.utc(2026, 11, 1))
    before_mine = mine.reload.attributes.except("status", "active")
    run_it
    assert_equal before, kept.reload.attributes
    assert_equal before_mine, mine.reload.attributes.except("status", "active")
    assert_equal [ "active", true ], mine.values_at(:status, :active)
    assert_equal 1, other.projects.count
    users(:onboarded).projects.destroy_all
    assert_equal [ 0, 0 ], run_it
  end

  test "running it twice changes nothing, and down does nothing" do
    archive_raw(project("A", age: 2), project("B", age: 1))
    run_it
    snapshot = statuses
    assert_equal [ 0, 0 ], run_it
    assert_equal snapshot, statuses
    assert_nothing_raised { ActiveRecord::Migration.suppress_messages { BringArchivedProjectsBack.new.down } }
    assert_equal snapshot, statuses
  end
end
