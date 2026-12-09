require "test_helper"
require_relative "../../support/ported_dms_helper"

# Dms::Milestones: first counted day ever, and halfway to the prize. Each once per player; the later milestone wins.
class Dms::MilestonesTest < ActiveSupport::TestCase
  include PortedDmsHelper

  setup do
    seed_ported(on: %w[milestone_first_session milestone_halfway])
    @user = player(prize_key: "tshirt") # 50 coins
    travel_to NOON
  end

  teardown { travel_back }

  def run_step(user = @user) = Dms::Milestones.call(user, now: Time.current)

  test "the seeded milestones are off, take part in the caps, and are offered once each" do
    seed_ported
    %w[milestone_first_session milestone_halfway].each do |key|
      seeded = dm_row(key)
      assert_not seeded.enabled?
      assert seeded.counts_toward_caps?
      assert_equal [ 1, 0 ], [ seeded.max_sends_per_user, seeded.holdout_percent ]
    end
  end

  test "a player's first counted day gets the first-day milestone, once" do
    code(@user, TODAY, 20)

    send = run_step
    assert_equal [ "milestone_first_session", "milestone:first_session", "queued" ], [ send.dm_message.key, send.subject_key, send.status ]
    assert_includes text_of(send), "Your first day is logged, with 20 minutes of coding to start your streak."
    assert_includes text_of(send), "toward your *#{Prize.find('tshirt').name}*"

    DmSend.update_all(created_at: NOON - 3.days, sent_at: NOON - 3.days, status: "sent")
    assert_nil run_step # already offered
  end

  test "a day that has not counted gets nothing, and neither does a veteran whose first counted day was long ago" do
    code(@user, TODAY, 10)
    assert_nil run_step

    veteran = player
    streak_of(veteran, 3)
    code(veteran, TODAY, 20)
    assert_nil run_step(veteran)
  end

  test "the first-day text reads fine for a player with no prize" do
    @user.update_columns(prize_key: nil)
    code(@user, TODAY, 20)
    assert_not_includes text_of(run_step), "toward"
  end

  test "halfway fires when the balance reaches half the price and is less than all of it" do
    give_coins(@user, 24)
    assert_nil run_step

    give_coins(@user, 1)
    send = run_step
    assert_equal [ "milestone_halfway", "milestone:halfway" ], [ send.dm_message.key, send.subject_key ]
    assert_equal "Halfway there! You have 25 of 50 coins toward your *#{Prize.find('tshirt').name}*.", text_of(send)
  end

  test "enough for the whole prize is not halfway, a free sticker or no prize has no halfway, and halfway is once" do
    give_coins(@user, 60)
    assert_nil run_step

    other = player(prize_key: nil)
    give_coins(other, 500)
    assert_nil run_step(other)

    half = player(prize_key: "tshirt")
    give_coins(half, 30)
    assert run_step(half)
    DmSend.update_all(created_at: NOON - 3.days, sent_at: NOON - 3.days, status: "sent")
    assert_nil run_step(half)
  end

  test "when halfway is reached the first-day milestone is never sent after it" do
    give_coins(@user, 30)
    code(@user, TODAY, 20)

    assert_equal "milestone_halfway", run_step.dm_message.key
    DmSend.update_all(created_at: NOON - 3.days, sent_at: NOON - 3.days, status: "sent")
    assert_nil run_step
  end

  test "a switched-off milestone writes nothing" do
    dm_row("milestone_first_session").update!(enabled: false)
    code(@user, TODAY, 20)
    assert_nil run_step
    assert_empty DmSend.all
  end
end
