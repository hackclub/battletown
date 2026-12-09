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
    code(@user, D[9], 600) # same day, after submitting: belongs to no ship (whole dates are the unit)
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
end
