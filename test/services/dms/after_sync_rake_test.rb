require "test_helper"
require "rake"
require_relative "../../support/notifications_helper"

class Dms::AfterSyncRakeTest < ActiveSupport::TestCase
  include NotificationsHelper

  test "hackatime:sync runs the engine DMs for each player it synced, after their hours" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("hackatime:sync")
    user = create_user
    HackatimeConnection.create!(user: user, hackatime_uid: "5151", access_token: "t", scopes: "profile read", connected_at: Time.current)
    order = []
    stub_method(Hackatime, :source_name, -> { "http" }) do
      stub_method(Hours::Sync, :call, ->(person, **) { order << [ :sync, person.id ]; Hours::Sync::Summary.empty }) do
        stub_method(Dms::AfterSync, :call, ->(person, **) { order << [ :after_sync, person.id ] }) do
          capture_io { Rake::Task["hackatime:sync"].execute(Rake::TaskArguments.new([ :target ], [ user.id.to_s ])) }
        end
      end
    end
    assert_equal [ [ :sync, user.id ], [ :after_sync, user.id ] ], order
  end
end
