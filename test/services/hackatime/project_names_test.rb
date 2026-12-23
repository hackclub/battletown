require "test_helper"
require_relative "../../support/hackatime_helper"
require_relative "../../support/ships_test_support"

# The Hackatime project names offered on the link page: the person's own, only usable ones, never logged.
class Hackatime::ProjectNamesTest < ActiveSupport::TestCase
  include HackatimeHelper
  include ShipsTestSupport

  setup { @user = users(:onboarded) }
  teardown { stop_fake_hackatime }

  def serve(body, status: 200)
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ status, body ] }
    fake
  end

  test "no connection, or one that needs reconnecting, is not ok and asks Hackatime nothing" do
    fake = serve({ "projects" => [] })
    assert_not Hackatime::ProjectNames.for(@user).ok?
    assert_equal :not_connected, Hackatime::ProjectNames.for(@user).reason

    connect_hackatime(@user, needs_reconnect: true)
    result = Hackatime::ProjectNames.for(@user.reload)
    assert_not result.ok?
    assert_equal :not_connected, result.reason
    assert_equal [], result.names
    assert_empty fake.requests
  end

  test "names come back sorted and de-duplicated, without unlinkable names or ones already linked, and blanks" do
    make_project(@user, hackatime: "mine")
    connect_hackatime(@user)
    serve({ "projects" => [ { "name" => "zeta" }, { "name" => "Alpha" }, { "name" => "alpha" }, { "name" => "zeta" }, { "name" => "mine" },
                            { "name" => "bad<name>" }, { "name" => "" }, { "name" => "x" * 121 }, "junk", { "total_seconds" => 5 } ] })
    result = Hackatime::ProjectNames.for(@user.reload)
    assert result.ok?
    assert_equal %w[Alpha alpha zeta], result.names
  end

  test "recent_names puts the newest heartbeat first, then most time, and is the alphabetical list when Hackatime sent no times" do
    connect_hackatime(@user)
    serve({ "projects" => [ { "name" => "alpha", "total_seconds" => 60, "most_recent_heartbeat" => "2026-11-01T10:00:00Z" },
                            { "name" => "beta", "total_seconds" => 9000, "most_recent_heartbeat" => "2026-10-01T10:00:00Z" },
                            { "name" => "gamma", "total_seconds" => 5 },
                            { "name" => "delta", "total_seconds" => 600, "most_recent_heartbeat" => "2026-11-01T10:00:00Z" },
                            { "name" => "eps", "total_seconds" => 1, "most_recent_heartbeat" => "not a time" } ] })
    result = Hackatime::ProjectNames.for(@user.reload)
    assert_equal %w[alpha beta delta eps gamma], result.names
    assert_equal %w[delta alpha beta gamma eps], result.recent_names
    assert_equal 9000, result.seconds["beta"]
    serve({ "projects" => [ { "name" => "b" }, { "name" => "a" } ] })
    assert_equal %w[a b], Hackatime::ProjectNames.for(@user.reload).recent_names
  end

  test "a project: keeps that project's own names in the list and still hides the names of the others" do
    mine = make_project(@user, name: "Mine", hackatime: "mine")
    make_project(@user, name: "Theirs", hackatime: "theirs")
    connect_hackatime(@user)
    serve({ "projects" => [ { "name" => "mine" }, { "name" => "theirs" }, { "name" => "free" } ] })
    assert_equal %w[free], Hackatime::ProjectNames.for(@user.reload).names
    assert_equal %w[free mine], Hackatime::ProjectNames.for(@user.reload, project: mine).names
  end

  test "left_out_linked is true only when a name Hackatime offered was left out because another project holds it" do
    mine = make_project(@user, name: "Mine", hackatime: "mine")
    connect_hackatime(@user)
    serve({ "projects" => [ { "name" => "mine" }, { "name" => "free" } ] })
    assert Hackatime::ProjectNames.for(@user.reload).left_out_linked?
    assert_not Hackatime::ProjectNames.for(@user.reload, project: mine).left_out_linked?, "its own link is kept in the list, not left out"
  end

  test "left_out_linked is false with no links, with a link Hackatime did not list, and when Hackatime cannot be asked" do
    make_project(@user, name: "Mine", hackatime: "unlisted")
    connect_hackatime(@user)
    serve({ "projects" => [ { "name" => "free" }, { "name" => "bad<name>" } ] })
    assert_not Hackatime::ProjectNames.for(@user.reload).left_out_linked?
    @user.projects.destroy_all
    assert_not Hackatime::ProjectNames.for(@user.reload).left_out_linked?
    serve({}, status: 500)
    assert_not Hackatime::ProjectNames.for(@user.reload).left_out_linked?
  end

  test "a short timeout gives up on a slow Hackatime instead of making the page wait" do
    connect_hackatime(@user)
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| sleep(1.5); [ 200, { "projects" => [ { "name" => "late" } ] } ] }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = Hackatime::ProjectNames.for(@user.reload, timeout: 0.4)
    assert_not result.ok?
    assert_equal :unavailable, result.reason
    # Net::HTTP would try a timed-out GET a second time (twice the wait); the page's deadline is one timeout.
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.75
  end

  test "it asks for the last year with archived projects, as the signed-in person only" do
    connect_hackatime(@user)
    fake = serve({ "projects" => [] })
    Hackatime::ProjectNames.for(@user.reload)
    request = fake.requests_for("GET", "/api/v1/authenticated/projects").sole
    assert_equal "true", request.query["include_archived"]
    assert_in_delta 365, (Time.zone.parse(request.query["end_date"]) - Time.zone.parse(request.query["start_date"])) / 86_400.0, 1.1
    assert_equal "Bearer #{SECRET_TOKEN}", request.headers["authorization"]
  end

  test "rejected credentials, a server error or garbage are not ok, and a rejected token marks the connection" do
    connect_hackatime(@user)
    serve({ "error" => "unauthorized" }, status: 401)
    assert_not Hackatime::ProjectNames.for(@user.reload).ok?
    assert @user.reload.hackatime_connection.needs_reconnect?
    stop_fake_hackatime

    @user.hackatime_connection.update!(needs_reconnect: false)
    serve({ "error" => "boom" }, status: 500)
    assert_not Hackatime::ProjectNames.for(@user.reload).ok?
    stop_fake_hackatime

    serve("<html>not json</html>")
    assert_not Hackatime::ProjectNames.for(@user.reload).ok?
  end

  test "the names are never logged" do
    connect_hackatime(@user)
    serve({ "projects" => [ { "name" => "probe-secret-project" } ] })
    logged = capture_logs { Hackatime::ProjectNames.for(@user.reload) }
    assert_not_includes logged, "probe-secret-project"
  end

  test "the window starts at the project time cutoff when that is later than a year ago and older than a week, in the person's own zone" do
    @user.update_columns(time_zone: "America/New_York")
    connect_hackatime(@user)
    fake = serve({ "projects" => [] })
    cutoff = Ships::Config.current.with(project_time_from: Date.current - 20)
    original = Ships::Config.instance_variable_get(:@current)
    Ships::Config.instance_variable_set(:@current, cutoff)
    Hackatime::ProjectNames.for(@user.reload)
    start = Time.iso8601(fake.requests_for("GET", "/api/v1/authenticated/projects").sole.query["start_date"])
    assert_equal (Date.current - 20).iso8601, start.in_time_zone("America/New_York").to_date.iso8601
    assert_equal 0, start.in_time_zone("America/New_York").hour
  ensure
    Ships::Config.instance_variable_set(:@current, original)
  end

  test "a project coded on in the last 7 days is offered even when the cutoff is more recent than that, so the list is not empty" do
    @user.update_columns(time_zone: "UTC")
    connect_hackatime(@user)
    fake = serve({ "projects" => [ { "name" => "before-cutoff" } ] })
    original = Ships::Config.instance_variable_get(:@current)
    Ships::Config.instance_variable_set(:@current, Ships::Config.current.with(project_time_from: Date.current - 2))
    result = Hackatime::ProjectNames.for(@user.reload)
    assert_equal %w[before-cutoff], result.names
    start = Time.iso8601(fake.requests_for("GET", "/api/v1/authenticated/projects").sole.query["start_date"])
    assert_equal (Date.current - 7).iso8601, start.utc.to_date.iso8601
  ensure
    Ships::Config.instance_variable_set(:@current, original)
  end
end
