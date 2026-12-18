require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/ships_test_support"

# The ship bar's numbers and marks (Dashboard::ShipBar): the window against the ship mark, the streak mark and the commit marks found from GitHub.
class Dashboard::ShipBarTest < ActiveSupport::TestCase
  include BossesHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 12, 10, 12)
  TODAY = Date.new(2026, 12, 10)

  setup do
    @user = users(:onboarded)
    @user.update_columns(signed_up_on: TODAY - 30, created_at: (TODAY - 30).in_time_zone("UTC"), pace_minutes: 300)
    @project = make_project(@user)
    Flipper.enable(:dashboard_v2)
  end

  # `seconds` of coding credited (recorded) at `at` today.
  def credit(seconds, hour, minute = 0)
    HourEntry.create!(user: @user, local_date: TODAY, seconds: seconds, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8),
                      recorded_at: Time.utc(2026, 12, 10, hour, minute))
  end

  # `seconds` of coding on an earlier local date of the same window (recorded then).
  def credit_earlier(seconds, days_ago: 1)
    date = TODAY - days_ago
    HourEntry.create!(user: @user, local_date: date, seconds: seconds, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8),
                      recorded_at: Time.utc(date.year, date.month, date.day, 15))
  end

  def bar(commits: nil, status: :ok, now: NOW)
    presenter = Dashboard::Presenter.new(user: @user.reload, now: now)
    return presenter.ship_bar unless commits || status != :ok

    result = Github::Result.new(status: status, commits: (commits || []).map { |at| { message: "A commit", at: at.to_f } }, repo: "octo/cat")
    built = nil
    stub_method(Github::Commits, :since, ->(**) { result }) { built = presenter.ship_bar }
    built
  end

  def marks(bar, key) = bar.marks.select { |mark| mark.key == key }

  test "off, there is no bar, and with no project there is none either" do
    Flipper.disable(:dashboard_v2)
    assert_nil Dashboard::Presenter.new(user: @user, now: NOW).ship_bar
    Flipper.enable(:dashboard_v2)
    @user.projects.destroy_all
    assert_nil Dashboard::Presenter.new(user: @user.reload, now: NOW).ship_bar
  end

  test "the scale ends at the daily goal, with the real time said in words" do
    credit(2 * 3600 + 5 * 60, 11)
    result = bar
    assert_equal 5 * 3600, result.goal_seconds
    assert_equal 7500, result.seconds
    assert_equal 41.67, result.fill_percent
    assert_equal "2h 05m", result.now_text
    assert_equal "Space Farm", result.project_name
    assert_equal %i[streak commit commit commit goal], result.marks.map(&:key), "5h goal: the ship mark (4h 30m) is 30m from the end, so they are joined"
    assert_equal [ 5.0, 20.0, 40.0, 60.0, 100.0 ], result.marks.map(&:percent)
    assert_equal [ "Streak", "Commit", "Commit", "Commit" ], result.marks.first(4).map(&:label)
    assert_equal [ "1h", "2h", "3h" ], marks(result, :commit).map(&:sub)
  end

  test "a short goal ends the bar sooner: 1h goal, the fill clamps at the end, the goal mark turns done and the ship mark is not drawn" do
    @user.update_columns(pace_minutes: 60)
    credit(30 * 60, 11)
    result = bar
    assert_equal 3600, result.goal_seconds
    assert_equal 50.0, result.fill_percent
    assert_equal %i[streak goal], result.marks.map(&:key), "the 1h commit mark falls on the goal's end and is joined to it"
    goal = marks(result, :goal).first
    assert_equal [ "Commit · Daily goal", "1h", 100.0, :pending, :end ], [ goal.label, goal.sub, goal.percent, goal.state, goal.align ]
    credit(50 * 60, 12)
    result = bar
    assert_equal 100.0, result.fill_percent
    assert_equal "1h 20m", result.now_text
    assert_equal :done, marks(result, :goal).first.state
  end

  test "the bar counts only today's coding: time from earlier days of the window never fills it" do
    credit_earlier(3 * 3600)
    result = bar
    assert_equal 0, result.seconds
    assert_equal 0.0, result.fill_percent
    assert_equal "0m", result.now_text
    assert_equal :pending, marks(result, :streak).first.state, "an earlier day never reads as a done streak"
    credit(34 * 60, 11)
    result = bar
    assert_equal 34 * 60, result.seconds
    assert_equal "34m", result.now_text
  end

  test "the bar's today is the player's own local date" do
    @user.update_columns(time_zone: "Pacific/Auckland") # NOW is 01:00 on the 11th there
    HourEntry.create!(user: @user, local_date: TODAY, seconds: 1800, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8),
                      recorded_at: Time.utc(2026, 12, 10, 8))
    assert_equal 0, bar.seconds
    assert_equal 1800, bar(now: Time.utc(2026, 12, 10, 12) - 14.hours).seconds
  end

  test "the ship mark stays due on the whole window, as the ship button is, though the bar is only today's" do
    credit_earlier(4 * 3600 + 40 * 60)
    credit(10 * 60, 11)
    result = bar
    assert_equal 600, result.seconds
    assert_equal :due, marks(result, :ship).first.state
    assert_equal 0.0, marks(result, :ship).first.percent
  end

  test "the ship mark stands where the window reaches 4h 30m on today's bar, and is not drawn past the goal" do
    ship = marks(bar, :ship).first
    assert_nil ship, "5h goal, nothing earlier: 4h 30m is 30m from the end, joined to the goal"
    assert_equal "Ship · Daily goal", marks(bar, :goal).first.label
    @user.update_columns(pace_minutes: 240)
    assert_empty marks(bar, :ship), "4h goal and a ship point at 4h 30m: off the bar"
    assert_equal "Daily goal", marks(bar, :goal).first.label
  end

  test "with 2h 30m coded before today and a 3h goal the ship mark is at 2h of today on a 3h bar, and every commit mark on the bar stays" do
    @user.update_columns(pace_minutes: 180)
    credit_earlier(2 * 3600 + 30 * 60)
    result = bar
    ship = marks(result, :ship).first
    assert_equal [ 66.67, "2h", 7200, :pending, :center ], [ ship.percent, ship.sub, ship.at_seconds, ship.state, ship.align ]
    assert_equal 10_800, result.goal_seconds
    assert_equal [ "Streak", "Commit", "Ship · Commit", "Commit · Daily goal" ], result.marks.map(&:label), "the 2h commit sits on the ship, the 3h one on the goal's end: joined, never dropped"
    assert_equal %i[streak commit ship goal], result.marks.map(&:key)
    assert_equal %i[commit commit commit], result.marks.flat_map { |mark| mark.parts ? mark.parts.select { |part| part.key == :commit }.map(&:key) : (mark.key == :commit ? [ :commit ] : []) }
    credit(2 * 3600, 11)
    assert_equal :due, marks(bar, :ship).first.state, "2h 30m earlier and 2h today is 4h 30m: the ship button's test"
  end

  test "a 4h goal with 2h 30m earlier shows the commit at 3h past the ship mark at 2h, and the 2h commit joined to the ship" do
    @user.update_columns(pace_minutes: 240)
    credit_earlier(2 * 3600 + 30 * 60)
    result = bar
    assert_equal [ "Streak", "Commit", "Ship · Commit", "Commit", "Daily goal" ], result.marks.map(&:label)
    assert_equal [ 900, 3600, 7200, 10_800, 14_400 ], result.marks.map(&:at_seconds)
  end

  test "marks nearer than the clearance are joined, the streak included" do
    @user.update_columns(pace_minutes: 180)
    credit_earlier(3 * 3600 + 55 * 60) # ship at 35m: the streak (15m) is 20m before it
    result = bar
    assert_equal :ship, result.marks.first.key
    assert_equal "35m", result.marks.first.sub
    assert_includes result.marks.first.label, "Streak"
  end

  test "with 4h 30m or more coded before today the ship mark is at the start and due" do
    @user.update_columns(pace_minutes: 60)
    credit_earlier(4 * 3600 + 40 * 60)
    result = bar
    ship = marks(result, :ship).first
    assert_equal [ 0.0, "now", 0, :due, :start ], [ ship.percent, ship.sub, ship.at_seconds, ship.state, ship.align ]
    assert_equal :goal, result.marks.last.key
    assert_equal %w[Ship Streak Commit\ ·\ Daily\ goal], result.marks.map(&:label), "on a 1h bar the streak (25% along) is not at the ship mark's place (0%): it stays its own mark, never joined as Ship · Streak"
    assert_equal [ 0.0, 25.0, 100.0 ], result.marks.map(&:percent)
  end

  test "marks are joined by their distance on the bar, not in minutes" do
    @user.update_columns(pace_minutes: 60)
    assert_equal [ "Streak", "Commit · Daily goal" ], bar.marks.map(&:label) # 25% apart: separate
    @user.update_columns(pace_minutes: 300)
    credit_earlier(4 * 3600 + 15 * 60) # ship at 15m: 5% from the streak (15m) too: same place, joined
    assert_equal "Streak · Ship", bar.marks.first.label
  end

  test "an empty or missing goal never divides the bar by zero, and a long goal keeps the ship mark where the window puts it" do
    credit(1800, 11)
    [ nil, 0 ].each do |minutes|
      presenter = Struct.new(:today).new(Struct.new(:goal_minutes).new(minutes))
      assert_operator Dashboard::ShipBar.goal_seconds(presenter), :>, 0, "#{minutes.inspect} minutes never divides the bar by zero"
    end
    @user.update_columns(pace_minutes: nil) # no pace chosen: the game's own goal
    assert_operator bar.goal_seconds, :>, 0
    assert_equal 100.0, bar.marks.last.percent
    stub_method(Dashboard::ShipBar, :goal_seconds, ->(_) { 8 * 3600 }) do
      result = bar
      assert_equal 8 * 3600, result.goal_seconds
      ship = marks(result, :ship).first
      assert_equal [ 56.25, "4h 30m" ], [ ship.percent, ship.sub ], "8h goal, nothing earlier: the ship mark at 4h 30m of 8h"
      assert_equal 6.25, result.fill_percent
    end
  end

  test "past the mark the fill stops at the end and the time keeps counting, and the ship mark is due" do
    credit(5 * 3600 + 5 * 60, 11)
    result = bar
    assert_equal 100.0, result.fill_percent
    assert_equal "5h 05m", result.now_text
    assert_equal :due, result.marks.last.state, "the ship mark is joined to the goal's end and due"
  end

  test "the streak mark carries the bonus and is done once today's streak day counts" do
    result = bar
    assert_equal :pending, marks(result, :streak).first.state
    assert_match(/\A15m(?: · \+[\d.]+%)?\z/, marks(result, :streak).first.sub)
    add_hours(@user, TODAY, 900)
    assert_equal :done, marks(bar, :streak).first.state, "even though the ship window is short"
  end

  test "commit marks: gold for a commit that fills them, pink for the latest mark passed with none, else neutral" do
    credit(3600, 9)
    credit(3600, 10, 15)
    credit(900, 11, 30)
    result = bar(commits: [ Time.utc(2026, 12, 10, 9, 30), Time.utc(2026, 12, 10, 8) ]) # the second is before any coding: ignored
    assert_equal :ok, result.commits_state
    assert_equal %i[done due pending], marks(result, :commit).map(&:state)
    assert_nil result.connect_step
  end

  # Coding is credited so that a commit at a given time has a known place: the credit recorded at or before it is its place.
  def commit_states(*credits, commits: [])
    credits.each { |seconds, hour, minute| credit(seconds, hour, minute || 0) }
    marks(bar(commits: commits), :commit).map(&:state)
  end

  test "a late commit clears the due mark and does not light the next one" do
    # 3h of coding by 11:00; one commit 85 seconds after the 1h line (place 3685): it answers the 1h mark, not the second hour.
    assert_equal %i[done due pending], commit_states([ 3685, 9 ], [ 3600, 10 ], [ 1500, 11 ], commits: [ Time.utc(2026, 12, 10, 9) ])
  end

  test "a commit before a mark still counts for it, while the hour is still running" do
    assert_equal %i[done pending pending], commit_states([ 2400, 9 ], commits: [ Time.utc(2026, 12, 10, 9) ])
  end

  test "a missed mark and a due mark together: only the latest passed is due" do
    assert_equal %i[missed due pending], commit_states([ 7800, 9 ])
  end

  test "a commit after the second mark fills it, and the first stays missed" do
    # 2h 20m coded, a commit at 2h 15m (8100): it fills the 2h mark. The 1h mark has no commit and a later mark has been reached: missed.
    assert_equal %i[missed done pending], commit_states([ 8100, 9 ], [ 300, 10 ], commits: [ Time.utc(2026, 12, 10, 9) ])
  end

  test "a commit after 3h clears a due 3h mark" do
    assert_equal %i[missed missed done], commit_states([ 3600, 9 ], [ 3600, 10 ], [ 3600, 11 ], [ 600, 11, 30 ], commits: [ Time.utc(2026, 12, 10, 11, 30) ])
    assert_equal %i[missed missed due], commit_states([ 12_000, 9 ]), "with no commit at all the 3h mark stays due while the bar runs on to the ship mark"
  end

  test "several commits minutes apart fill the marks in order, one each" do
    # The real case: one commit at 3685 s, then three at about 7641 s, with 10148 s coded: all three marks are done.
    result = commit_states([ 3685, 9 ], [ 3956, 10 ], [ 2507, 11 ], commits: [ Time.utc(2026, 12, 10, 9), Time.utc(2026, 12, 10, 10), Time.utc(2026, 12, 10, 10), Time.utc(2026, 12, 10, 10) ])
    assert_equal %i[done done done], result
  end

  test "two commits in the same late hour fill that mark and then the hour they landed in" do
    assert_equal %i[missed done done], commit_states([ 7300, 9 ], [ 400, 10 ], commits: [ Time.utc(2026, 12, 10, 9), Time.utc(2026, 12, 10, 9) ])
  end

  test "three quick commits just after the 1h line fill only marks 1 and 2: the third finds both filled and counts for nothing" do
    t = Time.utc(2026, 12, 10, 9)
    assert_equal %i[done done pending], commit_states([ 3900, 9 ], commits: [ t, t, t ]), "marks 1 and 2 are gold, mark 3 is not lit by the third commit"
  end

  test "when commits cannot be seen every commit mark stays pending, however long the player has coded" do
    credit(8000, 9)
    unseen = bar(commits: nil, status: :no_connection)
    assert_equal :unknown, unseen.commits_state
    assert_equal %i[pending pending pending], marks(unseen, :commit).map(&:state)
  end

  test "a commit is placed in today's coding: one from an earlier day is on no mark, and earlier hours do not push today's commit to a later one" do
    credit_earlier(3600)
    credit(1800, 11)
    result = bar(commits: [ Time.utc(2026, 12, 9, 15, 30), Time.utc(2026, 12, 10, 11, 30) ])
    # (1h earlier puts the ship mark at 3h 30m of today, so the 3h commit mark, 30m before it, is left out)
    assert_equal %i[done pending], marks(result, :commit).map(&:state)
    result = bar(commits: [ Time.utc(2026, 12, 9, 15, 30) ])
    assert_equal %i[pending pending], marks(result, :commit).map(&:state)
  end

  test "a commit while the hour is still running is gold at once" do
    credit(1800, 11)
    result = bar(commits: [ Time.utc(2026, 12, 10, 11, 30) ])
    assert_equal %i[done pending pending], marks(result, :commit).map(&:state)
  end

  test "no commits found with GitHub answering: nothing is gold" do
    credit(3600 + 1200, 11)
    result = bar(commits: [])
    assert_equal %i[due pending pending], marks(result, :commit).map(&:state)
  end

  test "when commits cannot be seen the marks are neutral, never pink, and the connect step says why" do
    credit(3 * 3600 + 600, 11)
    { no_connection: :connect_github, no_repo: :pick_repo, not_found: nil, error: nil, off: nil, not_github: nil }.each do |status, step|
      result = bar(commits: [], status: status)
      assert_equal :unknown, result.commits_state, status.to_s
      assert_equal %i[pending pending pending], marks(result, :commit).map(&:state), status.to_s
      step ? assert_equal(step, result.connect_step, status.to_s) : assert_nil(result.connect_step, status.to_s)
      assert_equal status, result.commits_status
    end
  end

  test "a player who does not use GitHub, or whose link is another git host, gets neutral marks and is never asked" do
    credit(3 * 3600 + 600, 11)
    asked = false
    @user.update_columns(github_opt_out_at: Time.current)
    stub_method(Github::Commits, :since, ->(**) { asked = true }) do
      result = Dashboard::Presenter.new(user: @user.reload, now: NOW).ship_bar
      assert_equal [ :unknown, :opted_out, nil ], [ result.commits_state, result.commits_status, result.connect_step ]
      assert_equal %i[pending pending pending], marks(result, :commit).map(&:state)
    end
    assert_not asked
    @user.update_columns(github_opt_out_at: nil)
    @project.update_columns(repo_url: "https://gitlab.com/octo/cat")
    result = Dashboard::Presenter.new(user: @user.reload, now: NOW).ship_bar
    assert_equal :manual, result.commits_status
  end

  test "GitHub is asked from a start that does not move during the day, so its one-minute cache is hit" do
    credit(1800, 9)
    froms = []
    result = Github::Result.new(status: :ok, commits: [], repo: "octo/cat")
    [ NOW, NOW + 3.hours + 7.minutes ].each do |now|
      stub_method(Github::Commits, :since, ->(**args) { froms << args.fetch(:from); result }) { Dashboard::Presenter.new(user: @user.reload, now: now).ship_bar }
    end
    assert_equal 1, froms.map(&:to_i).uniq.size
    assert_equal Time.utc(2026, 12, 10), froms.first
  end

  test "the ledger is read for the commits' places once, however many commits" do
    credit(3600, 9)
    commits = Array.new(30) { |index| Time.utc(2026, 12, 10, 9) + index.minutes }
    queries = []
    counter = ->(*, payload) { queries << payload[:sql] unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
    presenter = Dashboard::Presenter.new(user: @user.reload, now: NOW)
    presenter.project
    presenter.today
    presenter.active_bonus_bps
    result = Github::Result.new(status: :ok, commits: commits.map { |at| { message: "c", at: at.to_f } }, repo: "octo/cat")
    stub_method(Github::Commits, :since, ->(**) { result }) do
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { presenter.ship_bar }
    end
    assert_equal 2, queries.size, queries.inspect # the ships that matter to the window, and the ledger rows
  end
end
