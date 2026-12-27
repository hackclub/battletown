require "test_helper"
require_relative "../../support/ported_dms_helper"

# Dms::PluginSetup: connected Hackatime a day ago, no Hackatime time at all. At most 2 sends, 72 hours apart.
class Dms::PluginSetupTest < ActiveSupport::TestCase
  include PortedDmsHelper

  setup do
    seed_ported(on: %w[plugin_setup])
    @user = player
    @connection = connect_hackatime(@user)
    travel_to NOON
  end

  teardown { travel_back }

  def step(user = @user, now: Time.current) = pacing_offer(Dms::PluginSetup, user, now: now)

  test "the seeded message is off with 2 sends and a 72 hour gap, and its button opens the editor guides" do
    seed_ported
    seeded = dm_row("plugin_setup")
    assert_not seeded.enabled?
    assert_equal [ 2, 72 ], [ seeded.max_sends_per_user, seeded.cooldown_hours ]

    seeded.update!(enabled: true)
    send = step
    elements = Dms::Content.for_send(send).blocks.last[:elements]
    assert_equal "Set up the plugin", elements.first[:text][:text]
    assert_equal OnboardingsHelper::HACKATIME_EDITOR_GUIDES_URL, Dms::Content.link_target(send, 0)
  end

  test "a player connected over a day ago with no Hackatime time is offered it" do
    send = step
    assert_equal [ "queued", "plugin_setup:2026-12-09" ], [ send.status, send.subject_key ]
    assert_includes text_of(send), "Hackatime plugin"
  end

  test "any Hackatime hour entry, even on an unlinked project, means the plugin works" do
    HourEntry.create!(user: @user, source: "hackatime", hackatime_project: "elsewhere", seconds: 60, local_date: TODAY - 1, idempotency_key: "k1")
    assert_nil step
  end

  test "a connection under 24 hours old, never synced, or needing a reconnect is left alone" do
    @connection.update!(connected_at: NOON - 23.hours)
    assert_nil step
    @connection.update!(connected_at: NOON - 3.days, last_synced_at: nil)
    assert_nil step
    @connection.update!(last_synced_at: NOON - 1.hour, needs_reconnect: true)
    assert_nil step
    assert_nil step(player) # no connection at all
  end

  test "at most two sends, 72 hours apart" do
    first = step
    assert first
    assert_nil step(now: NOON + 71.hours)
    DmSend.update_all(created_at: NOON, sent_at: NOON, status: "sent")

    assert step(now: NOON + 73.hours)
    DmSend.where.not(id: first.id).update_all(created_at: NOON + 73.hours, sent_at: NOON + 73.hours, status: "sent")
    assert_nil step(now: NOON + 200.hours)
    assert_equal 2, DmSend.count
  end
end
