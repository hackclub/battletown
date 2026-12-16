require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/nps_stages_helper"

# /admin/nps with staged timing: the per-stage section, the note about scores that are no longer comparable, and the staged wording of the cadence panel.
class AdminNpsStagesTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include NpsStagesHelper

  setup do
    Flipper.enable(:nps)
    ENV.delete("AIRTABLE_TOKEN") # Unified cannot be read: the page shows Battletown's own figures
    @admin = users(:onboarded)
  end

  teardown { Airtable::Config.reset! }

  def stage_row(name) = css_select("section[aria-labelledby=nps-stages] tbody tr").find { |row| row.at_css("th").children.first.text.strip == name }.css("td").map { |cell| cell.text.strip }

  test "the page lists every stage with its counts and the score of its answers" do
    a = stage_player
    b = stage_player
    make_ask(a, "played", closed_at: Time.current, outcome: "answered")
    make_ask(b, "played")
    make_ask(a, "stuck", closed_at: Time.current, outcome: "moot")
    NpsResponse.create!(user: a, score: 10, improve: "Words.", source: "orpheus", answered_at: 1.day.ago, answered_on: 1.day.ago.to_date, prompt_window_date: Date.yesterday, stage: "played")
    as_admin(@admin)
    get admin_nps_path
    assert_response :success
    assert_select "section[aria-labelledby=nps-stages] h2", "Asks by stage"
    assert_equal %w[Played Stuck Closing], css_select("section[aria-labelledby=nps-stages] tbody th").map { |cell| cell.children.first.text.strip }
    assert_select "section[aria-labelledby=nps-stages] tbody th small", 3
    assert_equal %w[Stage Score Answered Dismissed Shown Opened], css_select("section[aria-labelledby=nps-stages] thead th").map { |cell| cell.text.strip }
    # Score, Answered, Dismissed, Shown, Opened
    assert_equal %w[+100 1 0 0 2], stage_row("Played")
    assert_equal %w[- 0 0 0 1], stage_row("Stuck")
    assert_equal %w[- 0 0 0 0], stage_row("Closing")
  end

  test "the note about timing appears once there is an answer to a staged ask, and gives its date" do
    as_admin(@admin)
    get admin_nps_path
    assert_select "#nps-timing-change", 0

    answered_at = Time.utc(2026, 12, 14, 9)
    NpsResponse.create!(user: stage_player, score: 8, improve: "Words.", source: "orpheus", answered_at: answered_at, answered_on: answered_at.to_date, prompt_window_date: answered_at.to_date, stage: "played")
    get admin_nps_path
    assert_select "#nps-timing-change", /14 Dec 2026/
    assert_select "#nps-timing-change", /not comparable/
    note = css_select("#nps-timing-change").first
    trend = css_select("#nps-trend").first
    assert_operator note.path, :<, trend.path, "the note sits above the trend"
  end

  test "the cadence panel talks about stages while the flag is on, and about the original clock while it is off" do
    as_admin(@admin)
    get admin_nps_path
    assert_select "#nps-cadence ~ *", /every 3 days/
    assert_select "#nps-cadence ~ dl dt", /On the longer wait/
    assert_select ".badge", /nps_stages: off/

    Flipper.enable(:nps_stages)
    get admin_nps_path
    assert_select "#nps-cadence ~ p", /when a player reaches a stage/
    assert_select "#nps-cadence ~ dl dt", /gap to end/
    assert_select "#nps-cadence ~ dl dt", text: /On the longer wait/, count: 0
    assert_select ".badge", /nps_stages: on/
  end

  test "the panel shows no person: only counts" do
    player = stage_player(display_name: "Zed Writer-Person", email: "zed@example.com")
    make_ask(player, "played")
    as_admin(@admin)
    get admin_nps_path
    assert_not_includes response.body, "Zed Writer-Person"
    assert_not_includes response.body, "zed@example.com"
  end
end
