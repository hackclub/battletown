require "test_helper"
require_relative "../../support/ported_dms_helper"

# Dms::Cheer: offered when the player's day first counts, once per local day, A/B against a no-DM holdout, with copy that renders for every kind of player.
class Dms::CheerTest < ActiveSupport::TestCase
  include PortedDmsHelper

  setup do
    seed_ported(on: %w[cheer], holdout: 0)
    @user = player(prize_key: "tshirt")
    travel_to NOON
  end

  teardown { travel_back }

  def cheer(user = @user, now: Time.current) = pacing_offer(Dms::Cheer, user, now: now)

  test "the seeded cheer is off, keeps out of the global caps, has no cooldown and a 50% holdout, with a progress and a streak wording" do
    seed_ported
    seeded = dm_row("cheer")

    assert_not seeded.enabled?
    assert_not seeded.counts_toward_caps?
    assert_equal [ 50, 0, "after_sync" ], [ seeded.holdout_percent, seeded.cooldown_hours, seeded.trigger ]
    assert_equal %w[progress streak], seeded.variants.map(&:label)
  end

  test "a day that has not reached the 15-minute mark gets no cheer" do
    code(@user, TODAY, 14)
    assert_nil cheer
    assert_empty DmSend.all
  end

  test "the sync that sees the day count offers the cheer, once, with the day and minutes kept" do
    code(@user, TODAY, 20)

    send = cheer
    assert_equal "queued", send.status
    assert_equal "cheer:2026-12-09", send.subject_key
    assert_equal [ "2026-12-09", 20, "20 minutes" ], send.vars.values_at("date", "minutes", "minutes_text")

    assert_nil cheer # the same day again: nothing new
    assert_equal 1, DmSend.count
  end

  test "a day blocked by the streak cooldown (coding after the last counted mark is not enough yet) gets no cheer" do
    streak_of(@user, 1)
    code(@user, TODAY, 20)
    DayMark.create!(user: @user, local_date: TODAY, reached_at: nil, source: "heartbeats")

    assert_nil cheer
    assert_empty DmSend.all
  end

  test "a cheer is not held back by the global caps or a recent DM" do
    other = create_dm(key: "other", trigger: "after_sync")
    DmSend.create!(user: @user, dm_message: other, dm_variant: other.variants.first, subject_key: "x", status: "sent", sent_at: NOON - 5.minutes)
    code(@user, TODAY, 20)

    assert_equal "queued", cheer.status
  end

  test "the next local day is a new cheer, even a few hours after the last one" do
    code(@user, TODAY - 1, 20)
    first = cheer(now: NOON - 1.day)
    assert_equal "cheer:2026-12-08", first.subject_key

    code(@user, TODAY, 20)
    second = cheer
    assert_equal "cheer:2026-12-09", second.subject_key
  end

  test "a player in the holdout is recorded with no DM, and the cheer is judged by the same rules" do
    dm_row("cheer").update!(holdout_percent: 100)
    code(@user, TODAY, 20)

    send = cheer
    assert_equal [ "held_out", true, "2026-12-09" ], [ send.status, send.holdout, send.vars["date"] ]
    assert_nil send.notification_id
    assert_equal 1, DmSend.count
  end

  test "nothing happens while the cheer is switched off, and no row is written" do
    dm_row("cheer").update!(enabled: false)
    code(@user, TODAY, 20)
    assert_nil cheer
    assert_empty DmSend.all
  end

  test "on a first counted day the first-day milestone speaks instead when it is on, and the cheer stays quiet" do
    dm_row("milestone_first_session").update!(enabled: true)
    code(@user, TODAY, 20)
    assert_nil cheer
    assert_empty DmSend.all

    dm_row("milestone_first_session").update!(enabled: false)
    assert_equal "queued", cheer.status
  end

  test "a veteran's counted day is not a first day, so the cheer is offered even with the milestone on" do
    streak_of(@user, 3)
    dm_row("milestone_first_session").update!(enabled: true)
    code(@user, TODAY, 20)

    assert_equal "queued", cheer.status
  end

  test "every seeded wording renders for a player with a prize, with a free sticker, with none, and on day 1 or day 9 of a streak" do
    seeded = dm_row("cheer")
    players = {
      "paid prize with coins" => player(prize_key: "tshirt").tap { |user| give_coins(user, 20) },
      "paid prize, no coins" => player(prize_key: "tshirt"),
      "enough coins" => player(prize_key: "tshirt").tap { |user| give_coins(user, 90) },
      "no prize" => player(prize_key: nil),
      "day 9 of a streak" => player(prize_key: "tshirt").tap { |user| streak_of(user, 8) }
    }
    free = Prize.free_signup
    players["free sticker"] = player(prize_key: free.key) if free

    players.each do |label, user|
      code(user, TODAY, 20)
      values = Dms::Cheer.vars(user, TODAY)
      seeded.variants.each do |variant|
        assert variant.renderable?(values.merge("dashboard_url" => "https://battletown.example/dashboard")), "#{variant.label} for #{label}"
      end
    end
  end

  test "the progress line is true: balance against price, never unshipped time called coins" do
    code(@user, TODAY, 20)
    assert_includes Dms::Cheer.vars(@user, TODAY)[:progress_line], "once it's approved"

    give_coins(@user, 20)
    assert_equal "You have 20 of 50 coins toward your *#{Prize.find('tshirt').name}*.", Dms::Cheer.vars(@user, TODAY)[:progress_line]
  end

  test "the streak line counts today and names what tomorrow earns from the real ramp" do
    streak_of(@user, 2)
    code(@user, TODAY, 20)
    values = Dms::Cheer.vars(@user, TODAY)

    assert_equal "That's 3 days in a row.", values[:streak_line]
    assert_equal [ 4, Dashboard::Presenter.percent_text(Game::BonusRamp.bps(4)) ], values.values_at(:next_day, :next_bonus)
    assert_equal Dms::Words.with_article(values[:next_bonus]), values[:next_bonus_text]
  end

  test "an unonboarded player and an admin get nothing" do
    code(@user, TODAY, 20)
    @user.update_columns(onboarded_at: nil)
    assert_nil cheer

    @user.update_columns(onboarded_at: Time.utc(2026, 11, 1))
    make_admin(@user) { assert_nil cheer }
  end
end
