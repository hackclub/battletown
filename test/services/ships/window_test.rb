require "test_helper"
require_relative "../../support/ships_test_support"

class Ships::WindowTest < ActiveSupport::TestCase
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }

  setup do
    @user = users(:onboarded)
    @project = make_project(@user)
  end

  def window = Ships::Window.call(@project)

  test "counts only time on Hackatime projects linked to this project" do
    code(@user, D[9], 2 * HOUR)
    code(@user, D[10], HOUR, hackatime: "other-thing")
    HourEntry.create!(user: @user, local_date: D[10], seconds: HOUR, source: "manual", note: "no project", idempotency_key: "np")
    other = make_project(@user, name: "Other", hackatime: "other-thing")
    code(users(:new_user), D[9], 5 * HOUR) # someone else's entries with the same name never count

    assert_equal 2 * HOUR, window.seconds
    assert_equal [ D[9], D[9] ], [ window.start_date, window.end_date ]
    assert_equal HOUR, Ships::Window.call(other).seconds
  end

  test "several linked Hackatime projects add up, with the first and last dates" do
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm-assets", link_method: "manual")
    code(@user, D[8], HOUR)
    code(@user, D[10], 30 * 60, hackatime: "space-farm-assets")
    result = window
    assert_equal HOUR + 1800, result.seconds
    assert_equal [ D[8], D[10] ], [ result.start_date, result.end_date ]
    assert_equal({ D[8] => HOUR, D[10] => 1800 }, result.seconds_by_date)
    assert_equal 0, result.hours_since_previous_ship_before_window
  end

  test "a project with no linked Hackatime project or no hours has an empty window" do
    unlinked = make_project(@user, name: "Loose", hackatime: nil)
    assert Ships::Window.call(unlinked).empty?
    assert_nil Ships::Window.call(unlinked).start_date
    assert window.empty?
  end

  test "negative adjustments net out and a day that nets to zero is left out" do
    code(@user, D[9], HOUR)
    HourEntry.create!(user: @user, local_date: D[9], seconds: -HOUR, source: "adjustment", note: "fix", hackatime_project: "space-farm", idempotency_key: "adj")
    code(@user, D[10], 600)
    assert_equal({ D[10] => 600 }, window.seconds_by_date)
  end

  test "starts on the local date after the previous submitted or approved ship" do
    code(@user, D[8], HOUR)
    code(@user, D[9], HOUR)
    first = submit_ship(@project)
    assert_equal D[9], first.window_end_date
    code(@user, D[10], 2 * HOUR)
    assert_equal({ D[10] => 2 * HOUR }, window.seconds_by_date)
    first.update_columns(status: "approved", approved_seconds: HOUR, reviewed_at: Time.current)
    assert_equal({ D[10] => 2 * HOUR }, window.seconds_by_date)
  end

  test "a rejected or withdrawn ship gives its window back" do
    code(@user, D[9], HOUR)
    ship = submit_ship(@project)
    assert window.empty?
    ship.update_columns(status: "withdrawn")
    assert_equal HOUR, window.seconds
    ship.update_columns(status: "changes_needed", rejection_reason: "no", reviewed_at: Time.current)
    assert_equal HOUR, window.seconds
  end

  test "a draft does not take the window" do
    code(@user, D[9], HOUR)
    submit_ship(@project, submit: false)
    assert_equal HOUR, window.seconds
  end

  # Coverage follows the Hackatime project, not the project it is linked to now.
  def move_link(from, to, name = "space-farm")
    from.hackatime_links.find_by!(hackatime_project: name).destroy!
    to.hackatime_links.create!(user_id: @user.id, hackatime_project: name, link_method: "manual")
  end

  test "moving a Hackatime link to another project never ships the same hours twice" do
    code(@user, D[8], 2 * HOUR)
    code(@user, D[9], 2 * HOUR)
    first = submit_ship(@project)
    first.update_columns(status: "approved", approved_seconds: first.coded_seconds, reviewed_at: Time.current)
    other = make_project(@user, name: "Space Farm 2", hackatime: nil)
    move_link(@project, other)

    assert Ships::Window.call(other).empty?
    assert_raises(Ships::Submit::NoHours) { submit_ship(other) }
    code(@user, D[10], 3 * HOUR)
    assert_equal({ D[10] => 3 * HOUR }, Ships::Window.call(other).seconds_by_date)
    assert window.empty?, "the old project has no link left, so nothing to ship"
  end

  test "a waiting ship holds its hours even after its Hackatime project moves, so two ships cannot cover them" do
    code(@user, D[9], 2 * HOUR)
    submit_ship(@project)
    other = make_project(@user, name: "Space Farm 2", hackatime: nil)
    move_link(@project, other)

    assert_raises(Ships::Submit::NoHours) { submit_ship(other) }
    code(@user, D[10], 2 * HOUR)
    assert_equal 2 * HOUR, submit_ship(other).coded_seconds
  end

  test "a rejected or withdrawn ship releases its hours to whichever project holds the link now" do
    code(@user, D[9], 2 * HOUR)
    ship = submit_ship(@project)
    other = make_project(@user, name: "Space Farm 2", hackatime: nil)
    move_link(@project, other)
    ship.update_columns(status: "withdrawn")
    assert_equal 2 * HOUR, Ships::Window.call(other).seconds
    ship.update_columns(status: "changes_needed", rejection_reason: "no", reviewed_at: Time.current)
    assert_equal 2 * HOUR, Ships::Window.call(other).seconds
  end

  test "each Hackatime project starts after the last ship that covered it" do
    code(@user, D[8], HOUR)
    first = submit_ship(@project)
    assert_equal [ "space-farm" ], first.hackatime_projects
    first.update_columns(status: "approved", approved_seconds: HOUR, reviewed_at: Time.current)
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm-assets", link_method: "manual")
    code(@user, D[7], 30 * 60, hackatime: "space-farm-assets") # never shipped, so it still counts
    code(@user, D[9], HOUR)
    assert_equal({ D[7] => 1800, D[9] => HOUR }, window.seconds_by_date)
    second = submit_ship(@project)
    assert_equal %w[space-farm space-farm-assets], second.hackatime_projects.sort
    assert window.empty?
  end

  test "a ship saved before coverage was recorded still blocks its own project's linked hours" do
    code(@user, D[8], HOUR)
    legacy = submit_ship(@project)
    legacy.update_columns(hackatime_projects: [])
    assert window.empty?
    code(@user, D[9], HOUR)
    assert_equal({ D[9] => HOUR }, window.seconds_by_date)
  end

  test "dates are the frozen local dates, so time zones and daylight saving are already settled in the ledger" do
    # 2026-11-01 is the day US clocks fall back: 25 local hours. Entries credited with an instant keep the user's local date.
    @user.update_columns(time_zone: "America/New_York")
    travel_to(Time.utc(2026, 11, 3, 12)) do
      Hours::Credit.call(user: @user, seconds: HOUR, source: "manual", at: Time.utc(2026, 11, 2, 3, 30), hackatime_project: "space-farm", note: "t", idempotency_key: "dst-1") # Nov 1, 22:30 local
      Hours::Credit.call(user: @user, seconds: HOUR, source: "manual", at: Time.utc(2026, 11, 2, 6, 30), hackatime_project: "space-farm", note: "t", idempotency_key: "dst-2") # Nov 2, 01:30 local
    end
    assert_equal({ D[1] => HOUR, D[2] => HOUR }, window.seconds_by_date)
  end

  test "time before the project time cutoff does not count on a project, and time on or after it does" do
    code(@user, D[19], 3 * HOUR)
    code(@user, D[22], 2 * HOUR)
    code(@user, D[23], HOUR)
    code(@user, D[24], 1800)
    config = Ships::Config.current.with(project_time_from: D[23])

    result = Ships::Window.call(@project, config: config)
    assert_equal HOUR + 1800, result.seconds
    assert_equal [ D[23], D[24] ], [ result.start_date, result.end_date ]
    assert_equal 6 * HOUR + 1800, Ships::Window.call(@project, config: config.with(project_time_from: nil)).seconds, "no cutoff counts everything since sign-up"
  end

  test "the cutoff never lets in time before the person's own first counted date" do
    @user.update_columns(signed_up_on: D[25], created_at: Time.utc(2026, 11, 25, 12))
    code(@user, D[24], HOUR)
    code(@user, D[26], HOUR)
    config = Ships::Config.current.with(project_time_from: D[23])
    assert_equal HOUR, Ships::Window.call(@project, config: config).seconds
  end

  test "the shared config sets 23 November as the cutoff and the test environment turns it off" do
    assert_nil Ships::Config.current.project_time_from
    shared = YAML.safe_load(ERB.new(Rails.root.join("config/game.yml").read).result, aliases: true).dig("shared", "ships")
    assert_equal "2026-11-23", shared["project_time_from"]
    raw = Rails.application.config_for(:game).fetch(:ships)
    assert_equal Date.new(2026, 11, 23), Ships::Config.from_hash(raw.merge(project_time_from: shared["project_time_from"])).project_time_from
  end

  test "a bad cutoff date in the config is refused" do
    raw = Rails.application.config_for(:game).fetch(:ships)
    assert_raises(ArgumentError) { Ships::Config.from_hash(raw.merge(project_time_from: "23/11/2026")) }
    assert_nil Ships::Config.from_hash(raw.merge(project_time_from: "")).project_time_from
  end

  # --- seconds_after: coding since a commit, with a sync that lands after the commit for coding before it ---

  def credited(seconds, recorded_at)
    HourEntry.create!(user: @user, local_date: D[10], seconds: seconds, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8), recorded_at: recorded_at)
  end

  test "seconds_after is the whole window with no time, and counts only entries recorded after the time" do
    commit = Time.utc(2026, 11, 10, 12)
    credited(1800, commit - 1.hour)
    credited(600, commit + 2.hours)
    assert_equal 2400, Ships::Window.seconds_after(@project, nil)
    assert_equal 600, Ships::Window.seconds_after(@project, commit)
  end

  test "a sync a minute after the commit cannot credit more than a minute of coding since it, however much it carries" do
    commit = Time.utc(2026, 11, 10, 12)
    credited(3 * HOUR, commit + 1.minute) # the player coded three hours, committed, and the sync only caught up a minute later
    assert_equal 60, Ships::Window.seconds_after(@project, commit)
  end

  test "a sync long after the commit counts everything it credits when the elapsed time covers it, and a later sync is never cut" do
    commit = Time.utc(2026, 11, 10, 12)
    credited(40 * 60, commit + 3.hours)
    credited(20 * 60, commit + 4.hours)
    assert_equal 60 * 60, Ships::Window.seconds_after(@project, commit)
    credited(20 * 60, commit + 5.minutes) # an early one: capped at its five minutes
    assert_equal 60 * 60 + 300, Ships::Window.seconds_after(@project, commit)
  end

  test "an entry recorded at or before the commit is never counted, and adjustments still net out" do
    commit = Time.utc(2026, 11, 10, 12)
    credited(600, commit)
    credited(900, commit + 1.hour)
    HourEntry.create!(user: @user, local_date: D[10], seconds: -300, source: "adjustment", note: "fix", hackatime_project: "space-farm", idempotency_key: "adj-after", recorded_at: commit + 2.hours)
    assert_equal 600, Ships::Window.seconds_after(@project, commit)
  end

  # --- positions: where commits fall in the window, for the bar's commit marks ---

  test "positions is the window's coded seconds before each time, the complement of seconds_after, for every time at once" do
    commit = Time.utc(2026, 11, 10, 12)
    credited(1800, commit - 2.hours)
    credited(1200, commit - 1.hour)
    credited(600, commit + 2.hours)
    times = [ commit - 3.hours, commit - 90.minutes, commit, commit + 5.hours ]
    positions = Ships::Window.positions(@project, times)
    assert_equal [ 0, 1800, 3000, 3600 ], positions
    times.each_with_index { |time, index| assert_equal 3600 - Ships::Window.seconds_after(@project, time), positions[index] }
  end

  test "positions cuts a late sync the same way seconds_after does: a sync a minute after the time carries at most a minute past it" do
    commit = Time.utc(2026, 11, 10, 12)
    credited(3 * HOUR, commit + 1.minute)
    assert_equal [ 3 * HOUR - 60 ], Ships::Window.positions(@project, [ commit ])
  end

  test "positions is empty for no times, zeros with nothing linked or no coding, and in the order of the times" do
    assert_equal [], Ships::Window.positions(@project, [])
    assert_equal [ 0, 0 ], Ships::Window.positions(@project, [ Time.utc(2026, 11, 10), Time.utc(2026, 11, 11) ])
    bare = make_project(@user, name: "Bare", hackatime: nil)
    assert_equal [ 0 ], Ships::Window.positions(bare, [ Time.utc(2026, 11, 10) ])
    early = Time.utc(2026, 11, 10, 8)
    credited(900, early)
    assert_equal [ 900, 0 ], Ships::Window.positions(@project, [ early + 1.day, early - 1.day ])
  end

  test "positions reads the ledger once however many times it is given: the ships that matter and the rows, two queries with the names at hand" do
    credited(900, Time.utc(2026, 11, 10, 8))
    times = Array.new(20) { |index| Time.utc(2026, 11, 10, 9) + index.hours }
    queries = []
    counter = ->(*, payload) { queries << payload[:sql] unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { Ships::Window.positions(@project, times, names: [ "space-farm" ]) }
    assert_equal 2, queries.size, queries.inspect
  end

  # Time coded on the previous ship's last date AFTER it was sent belongs to the next window (the ledger is append-only, so the ship's frozen day
  # holds only what was recorded before it was submitted).
  def record(date, seconds, at, hackatime: "space-farm")
    code(@user, date, seconds, hackatime: hackatime).tap { |entry| HourEntry.connection.execute("UPDATE hour_entries SET recorded_at = #{HourEntry.connection.quote(at)} WHERE id = #{entry.id}") }
  end

  test "time coded on the last shipped date after the ship was sent goes to the next window, and no second is on two ships" do
    record(D[8], 2000, Time.utc(2026, 11, 8, 20))
    record(D[9], 2519, Time.utc(2026, 11, 9, 19))
    first = travel_to(Time.utc(2026, 11, 9, 20)) { submit_ship(@project) }
    assert_equal({ D[8] => 2000, D[9] => 2519 }, first.daily_seconds_by_date)
    assert window.empty?

    record(D[9], 984, Time.utc(2026, 11, 9, 21))
    result = window
    assert_equal({ D[9] => 984 }, result.seconds_by_date)
    assert_equal [ D[9], D[9] ], [ result.start_date, result.end_date ]
    assert_equal 984, Ships::Window.seconds_after(@project, nil)

    second = travel_to(Time.utc(2026, 11, 9, 22)) { submit_ship(@project) }
    assert_equal({ D[9] => 984 }, second.daily_seconds_by_date)
    assert_equal first.coded_seconds + second.coded_seconds, HourEntry.sum(:seconds), "every second is on exactly one ship"
    assert window.empty?
    assert_not second.first_on_project?
    assert first.first_on_project?

    record(D[9], 60, Time.utc(2026, 11, 9, 23)) # a third piece the same day
    code(@user, D[10], 100)
    assert_equal({ D[9] => 60, D[10] => 100 }, window.seconds_by_date)
  end

  test "only the last shipped date is reopened: a late sync on an older date stays covered" do
    record(D[9], HOUR, Time.utc(2026, 11, 9, 10))
    travel_to(Time.utc(2026, 11, 9, 11)) { submit_ship(@project) }
    record(D[8], 500, Time.utc(2026, 11, 9, 12))
    assert window.empty?
  end

  test "a Hackatime name the ship did not cover counts from the start; a covered one only after the ship" do
    record(D[9], HOUR, Time.utc(2026, 11, 9, 10))
    travel_to(Time.utc(2026, 11, 9, 11)) { submit_ship(@project) }
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "extra", link_method: "manual")
    record(D[9], 200, Time.utc(2026, 11, 9, 9), hackatime: "extra")
    record(D[9], 300, Time.utc(2026, 11, 9, 12))
    assert_equal({ D[9] => 500 }, window.seconds_by_date)
  end

  test "a withdrawn ship gives everything back" do
    record(D[9], HOUR, Time.utc(2026, 11, 9, 10))
    ship = travel_to(Time.utc(2026, 11, 9, 11)) { submit_ship(@project) }
    record(D[9], 300, Time.utc(2026, 11, 9, 12))
    assert_equal({ D[9] => 300 }, window.seconds_by_date)
    ship.update_columns(status: "withdrawn")
    assert_equal({ D[9] => HOUR + 300 }, window.seconds_by_date)
  end

  test "seconds_after counts late time from the commit moment, capped by the clock" do
    record(D[9], HOUR, Time.utc(2026, 11, 9, 10))
    travel_to(Time.utc(2026, 11, 9, 11)) { submit_ship(@project) }
    record(D[9], 984, Time.utc(2026, 11, 9, 11, 30))
    assert_equal 984, Ships::Window.seconds_after(@project, Time.utc(2026, 11, 9, 11))
    assert_equal 600, Ships::Window.seconds_after(@project, Time.utc(2026, 11, 9, 11, 20)) # only 10 minutes passed since
  end
end
