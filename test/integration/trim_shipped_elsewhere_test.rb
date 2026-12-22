require "test_helper"
require_relative "../support/ships_test_support"

# Time a project already shipped to another program is left out BEFORE it is shown (Ships::ShippedElsewhere, flag `trim_shipped_elsewhere`, which needs `double_claim_floor`).
# The player codes Nov 7, 8 and 9 (an hour each) on "ToolTest". The Unified search and Cupid are injected; a page never calls either.
class TrimShippedElsewhereTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include ActiveJob::TestHelper

  D = ->(day) { Date.new(2026, 11, day) }
  EMAIL = "zane.example@example.com".freeze
  RECORD = "recTerra000000000".freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), display_name: "Casey Teen", email: EMAIL)
    @project = make_project(@user, name: "ToolTest", hackatime: "ToolTest")
    @project.update_columns(repo_url: "https://github.com/zanethedev/tooltest", demo_url: "https://zanethedev.github.io/One-Thing")
    (7..9).each { |day| code(@user, D[day], HOUR, hackatime: "ToolTest") }
    @was_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    @config = Airtable::UnifiedLookupConfig.current
    @answer = []
    @searches = 0
    UnifiedYsws::DoubleClaim.searcher = ->(_ship, _email) { @searches += 1; @answer }
    Flipper.enable(:double_claim_floor)
    Flipper.enable(:trim_shipped_elsewhere)
  end

  teardown do
    UnifiedYsws::DoubleClaim.searcher = nil
    Ships::ShippedElsewhere.cupid_ships = nil
    Rails.cache = @was_cache
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  # Another program's record of the same repository and playable link.
  def link_record(approved: "2026-11-08", id: RECORD, program: "Tickets")
    { "id" => id, "createdTime" => "2026-11-08T10:00:00.000Z",
      "fields" => { @config.field(:code_url) => "https://github.com/zanethedev/tooltest", @config.field(:playable_url) => "https://zanethedev.github.io/One-Thing/",
                    @config.field(:program) => [ id ], @config.field(:program_name) => program, @config.field(:approved_at) => approved,
                    @config.field(:hours) => 5.0, @config.field(:email) => EMAIL } }
  end

  # A record of the same person that only names the Hackatime project (the Terra format when `text` carries a range).
  def name_record(text, approved: "2026-11-20", id: "recName00000000000", program: "Terra")
    { "id" => id, "createdTime" => "2026-11-08T10:00:00.000Z",
      "fields" => { @config.field(:program) => [ id ], @config.field(:program_name) => program, @config.field(:approved_at) => approved, @config.field(:hours) => 5.0,
                    @config.field(:email) => EMAIL, @config.field(:hours_justification) => text } }
  end

  def refresh = Ships::ShippedElsewhere.refresh(@project.reload)
  def days = Ships::Window.call(@project.reload).seconds_by_date.keys

  test "a link tie trims from the start: the window, the form and the ship all say the same" do
    @answer = [ link_record ]
    assert_equal 3 * HOUR, Ships::Window.call(@project).seconds

    outcome = refresh
    assert_equal [ :checked, 1 ], [ outcome.status, outcome.floors ]
    assert_equal [ D[9] ], days
    assert_equal [ "Tickets" ], Ships::ShippedElsewhere.programs(@project, Ships::Window.call(@project))

    sign_in_as @user
    get new_project_ship_path(@project)
    assert_response :success
    assert_select ".ship-submit", text: /Submit 1 hour for review/
    assert_select ".ship-side__hours", text: "1 hour"
    assert_select ".ship-item__sub", text: "Time you shipped to Tickets isn't counted here."

    ship = Ships::Submit.call(project: @project, attributes: ship_attrs, submit: true)
    assert_equal [ HOUR, D[9], D[9], { "2026-11-09" => HOUR } ], [ ship.coded_seconds, ship.window_start_date, ship.window_end_date, ship.daily_seconds ]
  end

  test "a name tie with a date range leaves out only the days that overlap it" do
    @answer = [ name_record("Hackatime Projects: ToolTest 11/8/2026-11/8/2026") ]
    outcome = refresh
    assert_equal [ 0, 1 ], [ outcome.floors, outcome.ranges ]
    assert_equal [ D[7], D[9] ], days
    assert_equal 2 * HOUR, Ships::Window.call(@project).seconds
    assert_equal [ "Terra" ], Ships::ShippedElsewhere.programs(@project, Ships::Window.call(@project))
  end

  test "a range that does not overlap the window (a Terra record from before) trims nothing" do
    @answer = [ name_record("Hackatime Projects: ToolTest 10/12/2026-10/18/2026", approved: "2026-11-20") ]
    outcome = refresh
    assert_equal [ :checked, 0, 0 ], [ outcome.status, outcome.floors, outcome.ranges ]
    assert_equal [ D[7], D[8], D[9] ], days
    assert_empty Ships::ShippedElsewhere.programs(@project, Ships::Window.call(@project))
  end

  test "a name tie with no range at all counts the name from the day after the approval" do
    @answer = [ name_record("Made this in Terra, the ToolTest project", approved: "2026-11-08") ]
    refresh
    assert_equal [ 1, 0 ], [ HackatimeNameFloor.count, HackatimeNameRange.count ]
    assert_equal [ D[9] ], days
  end

  # Project 135, 2026-12-22: a 1.5 h record that only named a Hackatime project took the project's whole earlier time.
  test "a name-only tie whose record counted fewer hours than the floor removes writes no floor" do
    @answer = [ name_record("Made this in Terra, the ToolTest project", approved: "2026-11-09").deep_merge("fields" => { @config.field(:hours) => 1.5 }) ]
    outcome = refresh
    assert_equal [ 0, 0 ], [ outcome.floors, HackatimeNameFloor.count ]
    assert_equal [ D[7], D[8], D[9] ], days
  end

  test "a name-only tie whose record counted at least the hours removed still floors (project 92)" do
    @answer = [ name_record("Made this in Terra, the ToolTest project", approved: "2026-11-08").deep_merge("fields" => { @config.field(:hours) => 2.0 }) ]
    refresh
    assert_equal 1, HackatimeNameFloor.count
    assert_equal [ D[9] ], days
  end

  test "a standing name-only row that fails the rule is lifted, not deleted" do
    @answer = [ name_record("Made this in Terra, the ToolTest project", approved: "2026-11-09").deep_merge("fields" => { @config.field(:hours) => 1.5 }) ]
    row = HackatimeNameFloor.create!(user: @user, hackatime_project: "ToolTest", source_record_id: "recName00000000000", program: "Terra", other_hours: 1.5,
                                     cutoff_date: D[9], cutoff_source: "approved_at")
    refresh
    row.reload
    assert row.lifted_at
    assert_nil row.lifted_by_id
    assert_equal "Other program counted fewer hours than this would remove", row.lifted_reason
    assert_equal [ D[7], D[8], D[9] ], days
    assert_equal 1, HackatimeNameFloor.count
  end

  test "a link tie is not subject to the hours rule" do
    @answer = [ link_record.deep_merge("fields" => { @config.field(:hours) => 0.1 }) ]
    refresh
    assert_equal 1, HackatimeNameFloor.standing.count
    assert_equal [ D[9] ], days
  end

  test "a record with no approval date trims nothing" do
    @answer = [ link_record(approved: nil) ]
    refresh
    assert_equal 0, HackatimeNameFloor.count
    assert_equal 3 * HOUR, Ships::Window.call(@project).seconds
  end

  test "Cupid's approved ships floor the time at the day it approved the latest" do
    @project.update_columns(demo_url: "https://cupid.hackclub.com/play/abc123")
    Ships::ShippedElsewhere.cupid_ships = ->(_id) { [ { "status" => "approved", "approvedHours" => 2.0, "reviewedAt" => Time.utc(2026, 11, 8, 12).to_i * 1000 }, { "status" => "pending" } ] }
    assert_equal :checked, refresh.status
    floor = HackatimeNameFloor.find_by!(source_record_id: "cupid:abc123")
    assert_equal [ "cupid_reviewed", "Cupid", D[8] ], [ floor.cutoff_source, floor.program, floor.cutoff_date ]
    assert_equal [ D[9] ], days
  end

  test "flag off: nothing is looked up, stored or trimmed" do
    Flipper.disable(:trim_shipped_elsewhere)
    @answer = [ link_record ]
    assert_equal :off, refresh.status
    assert_equal 0, @searches
    assert_equal 0, HackatimeNameFloor.count
    assert_equal 3 * HOUR, Ships::Window.call(@project).seconds
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select ".ship-item__sub", count: 0
    assert_select ".ship-submit", text: /Submit 3 hours for review/
  end

  test "a range stored while the flag is off is ignored" do
    HackatimeNameRange.create!(user: @user, hackatime_project: "ToolTest", from_date: D[8], to_date: D[8], source_record_id: "recX", program: "Terra")
    Flipper.disable(:trim_shipped_elsewhere)
    assert_equal 3 * HOUR, Ships::Window.call(@project).seconds
  end

  test "a page render never calls the Unified DB or Cupid, it only queues the look" do
    Ships::ShippedElsewhere.cupid_ships = ->(_id) { raise "Cupid was called" }
    sign_in_as @user
    assert_enqueued_with(job: Ships::TrimShippedElsewhereJob) do
      get new_project_ship_path(@project)
    end
    assert_response :success
    assert_equal 0, @searches
    get dashboard_path
    assert_equal 0, @searches
  end

  test "the backstop after a submit changes nothing when the cutoff was stored ahead" do
    @answer = [ link_record ]
    refresh
    ship = Ships::Submit.call(project: @project, attributes: ship_attrs, submit: true)
    assert_equal HOUR, ship.coded_seconds
    result = Ships::DoubleClaimFloor.call(ship.reload)
    assert_not result.changed?, "the ship was already trimmed: #{result.status}"
    assert_equal HOUR, ship.reload.coded_seconds
    assert_nil ShipCutoffChange.find_by(ship_id: ship.id)
  end

  test "a range in force when a ship was sent still reproduces its numbers (the replay)" do
    @answer = [ name_record("Hackatime Projects: ToolTest 11/8/2026-11/8/2026") ]
    refresh
    ship = Ships::Submit.call(project: @project, attributes: ship_attrs, submit: true)
    assert_equal 2 * HOUR, ship.coded_seconds
    replayed = Ships::Window.replay(ship, floors: {})
    assert_equal({ D[7] => HOUR, D[9] => HOUR }, replayed)
  end

  test "a project with a ship waiting is left alone" do
    Ships::Submit.call(project: @project, attributes: ship_attrs, submit: true)
    @answer = [ link_record ]
    assert_equal :waiting, refresh.status
    assert_equal 0, @searches
  end

  test "Unified down: nothing changes and the answer is not kept as fresh for long" do
    Ships::ShippedElsewhere.double_claim = ->(_ship) { UnifiedYsws::DoubleClaim::Verdict.unchecked("timeout") }
    assert_equal :unchecked, refresh.status
    assert_equal 3 * HOUR, Ships::Window.call(@project).seconds
  ensure
    Ships::ShippedElsewhere.double_claim = nil
  end

  test "the player-facing double-dip warning is gone for a record the trim covers, and stays for a game listed on Cupid" do
    claim = UnifiedYsws::DoubleClaim::Claim.new(record_id: "rec1", programs: [ "Tickets" ], approved_at: "2026-11-08", created_at: nil, hours: 3.0, kinds: [ "code_url" ], ties: [],
                                                phrases: [], possible: true, same_person: true)
    verdict = UnifiedYsws::DoubleClaim::Verdict.new(status: :checked, claims: [ claim ], recent: 0, reason: nil)
    context = ->(cupid) do
      Ships::Warnings::Context.new(ship_id: nil, coded_seconds: 3600, daily_seconds: {}, time_zone: "UTC", window_from: Time.current, as_of: Time.current, ai_seconds: nil, repo_url: "",
                                   demo_url: "", source: nil, repo_for: nil, double_claim: -> { verdict }, cupid: -> { cupid })
    end
    Flipper.disable(:trim_shipped_elsewhere)
    assert Ships::Warnings::DoubleDip.call(context.call(nil)).warn?, "today's behavior with the flag off"
    Flipper.enable(:trim_shipped_elsewhere)
    assert_not Ships::Warnings::DoubleDip.call(context.call(nil)).warn?
    assert Ships::Warnings::DoubleDip.call(context.call({ "listed" => true })).warn?
  end
end
