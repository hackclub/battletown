require "test_helper"
require_relative "../../support/notifications_helper"

class Hackatime::SyncOrderTest < ActiveSupport::TestCase
  include NotificationsHelper

  def connect(user, last_synced_at, needs_reconnect: false)
    HackatimeConnection.create!(user: user, hackatime_uid: (user.id + 1000).to_s, access_token: "t", connected_at: Time.utc(2026, 11, 1),
                                last_synced_at: last_synced_at, needs_reconnect: needs_reconnect)
  end

  test "players never synced come first, then the least recently synced, ids breaking ties" do
    recent = create_user
    oldest = create_user
    never = create_user
    never_too = create_user
    broken = create_user
    connect(recent, Time.utc(2026, 12, 21, 10))
    connect(oldest, Time.utc(2026, 12, 20, 10))
    connect(never, nil)
    connect(never_too, nil)
    connect(broken, nil, needs_reconnect: true)

    assert_equal [ never.id, never_too.id, oldest.id, recent.id ], Hackatime::SyncOrder.user_ids
  end

  test "a single user id narrows the list, and each_user yields users in that order" do
    first = create_user
    second = create_user
    connect(first, Time.utc(2026, 12, 21))
    connect(second, Time.utc(2026, 12, 1))

    assert_equal [ second.id ], Hackatime::SyncOrder.user_ids(second.id)
    seen = []
    Hackatime::SyncOrder.each_user([ second.id, 0, first.id ]) { |user| seen << user.id }
    assert_equal [ second.id, first.id ], seen
  end
end
