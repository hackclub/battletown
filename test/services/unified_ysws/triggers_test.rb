require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/unified_airtable_helper"

# A real staff approval (Ships::Approve) with the push wired to its after-commit event: the ship is queued once, nothing talks to Airtable during
# the approval, and nothing the push does can break the approval or its coins.
class UnifiedYsws::TriggersTest < ActiveSupport::TestCase
  include CoinsHelper
  include ShipsTestSupport
  include UnifiedAirtableHelper

  D = ->(day) { Date.new(2026, 11, day) }
  APPROVED_AT = Time.utc(2026, 11, 10, 12)

  setup do
    @player = build_user(created_on: D[1])
    @reviewer = users(:onboarded)
    @project = make_project(@player)
    (1..3).each { |day| code(@player, D[day], HOUR) }
    @ship = submit_ship(@project)
  end

  def approve(ship = @ship) = Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, reduction_reason: "Fewer hours", now: APPROVED_AT)

  test "with the flag on, an approval queues the ship once and nudges the job; no request goes to Airtable during the approval" do
    with_unified_flag do
      assert approve.approved?
      assert_not approve(@ship.reload).approved?, "a second click changes nothing"
      UnifiedYsws::Triggers.ship_approved(ship_id: @ship.id) # a replayed event
    end

    assert_equal [ [ @ship.id, "pending" ] ], UnifiedAirtablePush.pluck(:ship_id, :status)
    assert_enqueued_jobs 2, only: UnifiedYsws::PushJob
    assert_empty @fake.requests
  end

  test "with the flag off an approval queues nothing" do
    assert approve.approved?

    assert_equal 0, UnifiedAirtablePush.count
    assert_no_enqueued_jobs only: UnifiedYsws::PushJob
  end

  test "a rejected ship is never queued, even with the flag on" do
    with_unified_flag do
      Ships::Reject.call(ship: @ship, reviewer: @reviewer, reason: "Needs a README", now: APPROVED_AT)
      UnifiedYsws::Triggers.ship_approved(ship_id: @ship.id)
    end

    assert_equal 0, UnifiedAirtablePush.count
  end

  test "when the push code raises, the approval and its coins still stand, and only the error class is logged" do
    log = StringIO.new
    was = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log)
    result = nil
    with_unified_flag do
      stub_method(UnifiedYsws::Push, :enqueue, ->(*) { raise ActiveRecord::StatementInvalid, "octo@example.com" }) { result = approve }
    end

    assert result.approved?
    assert_equal "approved", @ship.reload.status
    assert_operator Coins::Balance.total(@player), :>, 0
    assert_equal 0, UnifiedAirtablePush.count
    assert_includes log.string, "unified.airtable: queueing an approved ship failed error=ActiveRecord::StatementInvalid"
    assert_not_includes log.string, "octo@example.com"
  ensure
    Rails.logger = was
  end

  test "the handler is subscribed once at boot, to the after-commit approval event" do
    listeners = ActiveSupport::Notifications.notifier.listeners_for("ship_approved.battletown")

    assert_operator listeners.size, :>=, 2, "the team bonus and the Unified push"
    assert_equal "ship_approved.battletown", UnifiedYsws::Triggers::EVENT
  end
end
