require "test_helper"
require_relative "../../support/fighters_helper"
require_relative "../../support/coins_helper"

# Only Hackatime time from a project the player has linked to one of their Battletown projects counts toward play
# (HourEntry.counted_toward_play). Manual credits and adjustments stay counted: they are deliberate staff corrections.
class Hours::LinkedProjectsOnlyTest < ActiveSupport::TestCase
  include FightersHelper
  include CoinsHelper

  TODAY = Date.new(2026, 11, 18)

  setup do
    @user = fighter("linkedonly", seconds: nil)
    Project.create!(user: @user, name: "Linked game", kind: "game").hackatime_links.create!(user_id: @user.id, hackatime_project: "linked", link_method: "manual")
    @boss = make_boss(spawned_at: NOW - 1.day)
  end

  # Hackatime-source time, the way Hours::Sync writes it.
  def hackatime(seconds, project:, ago: 1.hour, date: nil)
    code_ago(@user, seconds, ago: ago, project: project, source: "hackatime", date: date)
  end

  test "Totals counts linked Hackatime time and ignores unlinked" do
    hackatime(7_200, project: "linked", date: TODAY)
    hackatime(14_400, project: "unlinked", date: TODAY)
    hackatime(3_600, project: nil, date: TODAY)

    assert_equal 7_200, Hours::Totals.seconds_for_date(@user, TODAY)
    assert_equal({ TODAY => 7_200 }, Hours::Totals.seconds_by_date(@user, TODAY..TODAY))
    assert_equal 7_200, Hours::Totals.seconds_in_range(TODAY..TODAY)
    assert_equal 1, Hours::Totals.active_user_count(TODAY)
    assert_equal 25_200, Hours::Totals.ledger_seconds_by_date(@user, TODAY..TODAY)[TODAY], "the raw ledger still holds everything"
  end

  test "unlinking a project drops its time from the totals, linking another brings it in" do
    hackatime(3_600, project: "later", date: TODAY)
    assert_equal 0, Hours::Totals.seconds_for_date(@user, TODAY)

    @user.projects.first.hackatime_links.create!(user_id: @user.id, hackatime_project: "later", link_method: "manual")
    assert_equal 3_600, Hours::Totals.seconds_for_date(@user, TODAY)
  end

  test "manual credits and adjustments stay counted without any link" do
    code_ago(@user, 1_800, project: nil, source: "manual", date: TODAY)
    add_hours(@user, TODAY, -600, source: "adjustment")

    assert_equal 1_200, Hours::Totals.seconds_for_date(@user, TODAY)
  end

  test "the fighter card shows about 2 hours when 2 hours are linked and 4 are not" do
    hackatime(7_200, project: "linked")
    hackatime(14_400, project: "unlinked", ago: 2.hours)

    circle = fighters_at(@boss).circles.sole
    assert_equal 120, circle.minutes
  end

  test "someone whose recent time is all on unlinked projects is not a fighter" do
    hackatime(14_400, project: "unlinked")

    assert_equal 0, fighters_at(@boss).total
  end

  test "the daily goal bar and the first-run flag follow linked time only" do
    zone_now = Time.utc(2026, 11, 18, 12)
    hackatime(14_400, project: "unlinked", date: TODAY)
    presenter = Dashboard::Presenter.new(user: @user, now: zone_now)
    assert_equal 0, presenter.today.minutes
    assert presenter.today.first_run, "nothing counted yet, so still a first run"

    hackatime(1_800, project: "linked", date: TODAY)
    presenter = Dashboard::Presenter.new(user: @user, now: zone_now)
    assert_equal 30, presenter.today.minutes
    refute presenter.today.first_run
  end

  test "streaks and the daily pace read linked time only" do
    hackatime(14_400, project: "unlinked", date: TODAY)
    snapshot = Dashboard::Streaks.call(user: @user, today: TODAY)
    assert_equal 0, snapshot.today_seconds
    refute snapshot.quick_today_met

    hackatime(900, project: "linked", date: TODAY)
    snapshot = Dashboard::Streaks.call(user: @user, today: TODAY)
    assert_equal 900, snapshot.today_seconds
    assert snapshot.quick_today_met

    # PrizePace and Game::BonusRamp read Game::HoursSource, which is Hours::Totals.
    assert_equal 15.0, Game::HoursSource.current.seconds_by_date(@user, TODAY..TODAY).values.sum / 60.0
  end
end
