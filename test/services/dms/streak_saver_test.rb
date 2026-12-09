require "test_helper"
require "rake"
require_relative "../../support/ported_dms_helper"

# Dms::StreakSaver: the evening DM for a streak of 2+ days whose day has not counted, once per streak, scanned every 15 minutes.
class Dms::StreakSaverTest < ActiveSupport::TestCase
  include PortedDmsHelper

  EVENING = Time.utc(2026, 12, 9, 19, 0)

  setup do
    seed_ported(on: %w[streak_saver])
    @user = player(prize_key: "tshirt")
    streak_of(@user, 3, through: EVENING)
    travel_to EVENING
  end

  teardown { travel_back }

  def saver(user = @user, now: Time.current) = Dms::StreakSaver.call(user, now: now)

  test "the seeded message is off, scheduled, and counts toward the caps" do
    seed_ported
    seeded = dm_row("streak_saver")
    assert_not seeded.enabled?
    assert_equal [ "scheduled", true ], [ seeded.trigger, seeded.counts_toward_caps? ]
  end

  test "a player with a 3-day streak and no coding yet tonight is offered the saver, with the streak, next day and bonus from the real ramp" do
    send = saver
    assert_equal "queued", send.status
    assert_equal [ 3, 4, "2026-12-09" ], send.vars.values_at("streak_days", "next_day", "date")
    assert_equal Dashboard::Presenter.percent_text(Game::BonusRamp.bps(4)), send.vars["next_bonus"]
    assert_equal 15, send.vars["mark_minutes"]
    assert_equal Dms::Words.with_article(send.vars["next_bonus"]), send.vars["next_bonus_text"]
    assert_equal "A 15-minute", send.vars["mark_session"]
    assert_includes text_of(send), "A 15-minute session before midnight makes it day 4, worth #{send.vars['next_bonus_text']} bonus on your coins."
    assert_equal "streak_saver:#{TODAY - 3}", send.subject_key
    assert_includes text_of(send), "Your 3-day streak"
  end

  test "the freeze note appears only once the freeze is used" do
    assert_equal "", saver.vars["freeze_note"]
    DmSend.delete_all
    DailyResult.where(user_id: @user.id, local_date: TODAY - 1).update_all(freeze_available: false)
    assert_includes saver.vars["freeze_note"], "freeze is used up"
  end

  test "a day that already counted, a streak of 1, no streak, or a player outside 18:00 to 21:00 gets nothing" do
    code(@user, TODAY, 20)
    assert_nil saver

    short = player
    streak_of(short, 1, through: EVENING)
    assert_nil saver(short)

    assert_nil saver(player)
    assert_nil saver(create_user.tap { |user| user.update_columns(signed_up_on: Date.new(2026, 11, 1)) })

    evening = player
    streak_of(evening, 3, through: EVENING)
    { Time.utc(2026, 12, 9, 17, 59) => false, Time.utc(2026, 12, 9, 21, 0) => false, Time.utc(2026, 12, 9, 20, 59) => true }.each do |at, offered|
      travel_to at
      assert_equal offered, !saver(evening).nil?, at.to_s
      DmSend.delete_all
    end
  end

  test "the evening is the player's own: 19:00 in Tokyo is 10:00 UTC, and a blank time zone is skipped" do
    tokyo = player.tap { |u| u.update_columns(time_zone: "Asia/Tokyo") }
    streak_of(tokyo, 3, through: Time.utc(2026, 12, 9, 10, 0))
    travel_to Time.utc(2026, 12, 9, 10, 0)
    assert saver(tokyo)

    blank = player
    streak_of(blank, 3, through: EVENING)
    blank.update_columns(time_zone: nil)
    assert_nil saver(blank, now: EVENING)
  end

  test "at most one per streak: a second scan, or the next evening of the same streak, offers nothing, but a new streak may be offered again" do
    assert saver
    assert_nil saver
    DmSend.update_all(created_at: EVENING - 2.days, sent_at: EVENING - 2.days, status: "sent")
    assert_nil saver(now: EVENING + 1.day)
    assert_equal 1, DmSend.count

    # A frozen day inside the streak does not start a new one.
    assert_equal TODAY - 3, Dms::StreakSaver.streak_start(@user)
    DailyResult.where(user_id: @user.id, local_date: TODAY - 2).update_all(freeze_used: true, freeze_available: false, quick_met: false, bonus_bps: 0)
    assert_equal TODAY - 3, Dms::StreakSaver.streak_start(@user)

    # A missed day with no freeze ends it: the next streak starts the day after.
    DailyResult.where(user_id: @user.id, local_date: TODAY - 2).update_all(freeze_used: false, quick_met: false, bonus_bps: 0, streak_15: 0)
    assert_equal TODAY - 1, Dms::StreakSaver.streak_start(@user)
  end

  test "it does not offer inside quiet hours" do
    stub_method(Notifications::QuietHours, :deferral, ->(*, **) { Time.current + 1.hour }) { assert_nil saver }
  end

  test "the scan finds players whose evening it is, offers once, and does nothing while the message is off" do
    other_zone = player.tap { |u| u.update_columns(time_zone: "America/Los_Angeles") } # 11:00 there
    streak_of(other_zone, 3, through: EVENING)

    result = Dms::StreakSaver.scan(now: Time.current)
    assert_equal [ 1, 1 ], [ result.scanned, result.offered ]
    assert_equal [ @user.id ], DmSend.pluck(:user_id)

    dm_row("streak_saver").update!(enabled: false)
    DmSend.delete_all
    assert_equal [ 0, 0 ], Dms::StreakSaver.scan(now: Time.current).then { |r| [ r.scanned, r.offered ] }
  end

  test "the rake task records its run and is on the schedule every 15 minutes" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("dms:streak_saver")
    capture_io { Rake::Task["dms:streak_saver"].execute }
    assert_equal 1, JobRun.where(name: "dms:streak_saver").count
    assert_equal 15, JobSchedule.jobs.fetch("dms:streak_saver")[:interval_minutes]
  end
end
