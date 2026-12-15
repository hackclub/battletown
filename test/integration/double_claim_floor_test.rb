require "test_helper"
require "rake"
require_relative "../support/ships_test_support"

# Another program's earlier claim moves the time a Hackatime name counts from (Ships::DoubleClaimFloor, HackatimeNameFloor, behind the flag double_claim_floor).
# The Unified search is injected as in double_claim_approval_test.rb. The player codes Nov 7, 8 and 9 (an hour each) on "ToolTest" and ships all three.
class DoubleClaimFloorTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include ActiveJob::TestHelper

  D = ->(day) { Date.new(2026, 11, day) }
  PLAYER_EMAIL = "zane.example@example.com".freeze
  RECORD = "recSCRAPSV20000000".freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), display_name: "Casey Teen", email: PLAYER_EMAIL)
    @project = make_project(@user, name: "ToolTest", hackatime: "ToolTest")
    @admin = users(:new_user)
    @admin.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    (7..9).each { |day| code(@user, D[day], HOUR, hackatime: "ToolTest") }
    @was_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    @config = Airtable::UnifiedLookupConfig.current
    @answer = []
    UnifiedYsws::DoubleClaim.searcher = ->(_ship, _email) { @answer.respond_to?(:call) ? @answer.call : @answer }
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @ship = Ships::Submit.call(project: @project, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/tooltest", demo_url: "https://zanethedev.github.io/One-Thing", tutorial_based: false), submit: true)
    Flipper.enable(:double_claim_floor)
  end

  teardown do
    UnifiedYsws::DoubleClaim.searcher = nil
    Rails.cache = @was_cache
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def sign_in_as_player
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def sign_in_admin
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @admin.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  # The other program's record: the same repository and playable link, approved on `approved`.
  def record(approved: "2026-11-08", id: RECORD, hours: 13.9, **fields)
    { "id" => id, "createdTime" => "2026-11-08T10:00:00.000Z",
      "fields" => { @config.field(:code_url) => "https://github.com/zanethedev/tooltest", @config.field(:playable_url) => "https://zanethedev.github.io/One-Thing/",
                    @config.field(:program) => [ id ], @config.field(:program_name) => "Tickets", @config.field(:approved_at) => approved,
                    @config.field(:hours) => hours, @config.field(:email) => PLAYER_EMAIL }.merge(fields) }
  end

  def floor!(cutoff: D[8], name: "ToolTest", id: RECORD, user: @user, ship: nil)
    HackatimeNameFloor.create!(user: user, hackatime_project: name, cutoff_date: cutoff, cutoff_source: "approved_at", source_record_id: id, program: "Tickets", other_hours: 13.9, ship_id: ship&.id)
  end

  def run_check(approved: "2026-11-08") = (@answer = [ record(approved: approved) ]).then { Rails.cache.clear; Ships::DoubleClaimFloor.call(@ship.reload) }

  def boss_seconds = Ship.boss_damaging.where(boss_id: @ship.boss_id).sum(Arel.sql(Bosses::Damage::SECONDS)).to_i

  test "flag off: nothing is found, stored or read, and the page is today's" do
    Flipper.disable(:double_claim_floor)
    @answer = [ record ]
    assert_equal :off, Ships::DoubleClaimFloor.call(@ship).status
    assert_equal 3 * HOUR, @ship.reload.coded_seconds
    assert_equal 0, HackatimeNameFloor.count
    floor!(cutoff: D[9], ship: @ship) # a stored row is ignored with the flag off
    assert_equal 0, Ships::Window.call(@project).seconds - 0 # the ship covers all three days
    other = make_project(@admin, name: "Other", hackatime: "other")
    code(@admin, D[8], HOUR, hackatime: "other")
    floor!(cutoff: D[8], name: "other", id: "recOFF", user: @admin)
    assert_equal HOUR, Ships::Window.call(other).seconds
    sign_in_admin
    get admin_ship_path(@ship)
    assert_select ".review-final__blockers .field[data-overridable=true] p", text: /Tickets approved 13\.9 hours on 11\/8\/2026/
    assert_select ".review-final__cutoff", count: 0
  end

  test "the cutoff day is out and the next day is in; the latest cutoff of a name wins; a lifted row counts for nothing" do
    other = make_project(@admin, name: "Other", hackatime: "other")
    (7..10).each { |day| code(@admin, D[day], HOUR, hackatime: "other") }
    floor!(cutoff: D[8], name: "other", id: "rec1", user: @admin)
    window = Ships::Window.call(other)
    assert_equal [ D[9], D[10] ], window.seconds_by_date.keys, "the entry on the cutoff date is left out, the next day counts"
    assert_equal D[9], window.start_date

    floor!(cutoff: D[9], name: "other", id: "rec2", user: @admin)
    assert_equal [ D[10] ], Ships::Window.call(other).seconds_by_date.keys, "the latest cutoff wins"
    assert_equal HOUR, Ships::Window.seconds_after(other, nil)

    HackatimeNameFloor.find_by!(source_record_id: "rec2").update!(lifted_at: Time.current, lifted_reason: "wrong project")
    assert_equal [ D[9], D[10] ], Ships::Window.call(other).seconds_by_date.keys, "a lifted cutoff stops counting"
  end

  test "hours are left: the waiting ship is rewritten in place, the boss sees the smaller ship, and approval needs no reason" do
    assert_equal 3 * HOUR, boss_seconds
    result = run_check(approved: "2026-11-08")
    assert_equal :recomputed, result.status
    @ship.reload
    assert_equal [ HOUR, D[9], D[9] ], [ @ship.coded_seconds, @ship.window_start_date, @ship.window_end_date ]
    assert_equal({ "2026-11-09" => HOUR }, @ship.daily_seconds)
    assert_equal HOUR, boss_seconds, "boss damage is derived from the ship, so it follows"
    assert_equal "submitted", @ship.status
    floor = HackatimeNameFloor.sole
    assert_equal [ "ToolTest", D[8], "Tickets", 3 * HOUR, HOUR ], [ floor.hackatime_project, floor.cutoff_date, floor.program, floor.seconds_before, floor.seconds_after ]

    Rails.cache.clear
    assert_empty Ships::ApprovalBlockers.call(@ship), "the record is before the new window, so it blocks nothing"
    sign_in_admin
    patch approve_admin_ship_path(@ship)
    assert_equal "approved", @ship.reload.status
    assert_equal HOUR, @ship.approved_seconds
    assert_empty @ship.approval_overrides
    paid = Coins::ShipPayout.call(approved_seconds: HOUR, coded_seconds_by_date: { D[9] => HOUR }, first_ship: true).base_coins
    assert_equal paid, @ship.coin_breakdown[:base], "coins are paid on the smaller ship"
    assert_equal "1 hour", UnifiedYsws::Row.hours_text(UnifiedYsws::Row.hours(@ship))
  end

  test "nothing left: the ship goes back with the one to-do, hits no boss, pays nothing, and the next ship counts only new time" do
    result = run_check(approved: "2026-11-09")
    assert_equal :returned, result.status
    @ship.reload
    assert_equal "changes_needed", @ship.status
    assert_equal [ "The hours on this ship were already counted in Tickets (13.9 hours approved Nov 9). The same hours can't count in two programs, so they won't count here. Keep building and ship again once you've added new work" ], @ship.review_todos
    assert_not @ship.boss_counted
    assert_not @ship.hours_spent
    assert_equal 0, boss_seconds
    assert_equal 0, CoinTransaction.where(reference_type: "Ship", reference_id: @ship.id).count
    assert_equal 0, Ships::Window.call(@project).seconds

    code(@user, D[10], HOUR, hackatime: "ToolTest")
    assert_equal HOUR, Ships::Window.call(@project).seconds, "only the time after the cutoff counts"
    next_ship = Ships::Submit.call(project: @project, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/tooltest", demo_url: "https://zanethedev.github.io/One-Thing", tutorial_based: false), submit: true)
    assert_equal [ HOUR, D[10] ], [ next_ship.coded_seconds, next_ship.window_start_date ]
  end

  test "a ship the cutoff returned shows only the to-do, with no reviewer line, no hours-are-yours line and no fix button; an ordinary changes-needed ship is unchanged" do
    run_check(approved: "2026-11-09")
    sign_in_as_player
    get ship_path(@ship)
    assert_response :success
    assert_select "#ship-result-heading", text: "Changes needed"
    assert_select ".ship-result__todos li", count: 1
    assert_select ".ship-result", text: /A reviewer asked for this/, count: 0
    assert_select ".ship-result", text: /Your hours are still yours/, count: 0
    assert_select "a", text: "Fix and ship again", count: 0
    assert Ships::DoubleClaimFloor.returned?(@ship)

    # Undone by staff: no longer the cutoff's return, so the ordinary page is back.
    HackatimeNameFloor.standing.update_all(lifted_at: Time.current, lifted_reason: "Not the same work")
    get ship_path(@ship)
    assert_select ".ship-result", text: /A reviewer asked for this/
    assert_select "a", text: "Fix and ship again"
  end

  test "the DM and the email of a ship the cutoff returned leave out the ship-again line and the button" do
    run_check(approved: "2026-11-09")
    row = Notification.new(user_id: @user.id, kind: "ship_changes_needed", subject_id: @ship.id)
    content = Notifications::Message.content(row, @user)
    assert_includes content.text, "\u2022 The hours on this ship were already counted in Tickets (13.9 hours approved Nov 9). The same hours can't count in two programs, so they won't count here."
    assert_not_includes content.text, "Do those and ship again"
    assert_empty content.blocks.select { |block| block[:type] == "actions" }

    values = Notifications::Email::Content.build(row, @user)
    assert values[:cutoff]
    html = with_feature(:email) { NotificationMailer.with(user: @user, values: values).ship_changes_needed.message }
    text = (html.text_part || html).body.decoded
    assert_not_includes text, "ship again whenever"
    assert_not_includes text, "Your hours are still yours"
    assert_not_includes text, "reviewer asked"
    assert_not_includes html.html_part.body.decoded, "Ship it again"
  end

  test "a person-and-project-name tie alone sets no cutoff and the reviewer blocker stays" do
    @answer = [ record("fields" => nil).merge("fields" => { @config.field(:program) => [ RECORD ], @config.field(:program_name) => "Tickets", @config.field(:approved_at) => "2026-11-08",
                                                           @config.field(:hours) => 2, @config.field(:email) => PLAYER_EMAIL, @config.field(:description) => "Made with ToolTest" }) ]
    assert_equal :none, Ships::DoubleClaimFloor.call(@ship).status
    assert_equal 0, HackatimeNameFloor.count
    assert_equal [ "double_claim" ], Ships::ApprovalBlockers.call(@ship).map(&:key)
  end

  test "Unified down changes nothing; running twice and the job run twice change nothing more" do
    @answer = -> { raise Airtable::Error::Timeout }
    assert_equal :unchecked, Ships::DoubleClaimFloor.call(@ship).status
    assert_equal [ 3 * HOUR, 0 ], [ @ship.reload.coded_seconds, HackatimeNameFloor.count ]

    @answer = [ record ]
    Rails.cache.clear
    ShipsDoubleClaimFloorJob.perform_now(@ship.id)
    after = @ship.reload.attributes.slice("coded_seconds", "daily_seconds", "window_start_date", "boss_hit_seconds")
    Rails.cache.clear
    ShipsDoubleClaimFloorJob.perform_now(@ship.id)
    assert_equal after, @ship.reload.attributes.slice("coded_seconds", "daily_seconds", "window_start_date", "boss_hit_seconds")
    assert_equal 1, HackatimeNameFloor.count
  end

  test "a ship sent for review enqueues the job only with the flag on" do
    other = make_project(@admin, name: "Other", hackatime: "other")
    code(@admin, D[8], HOUR, hackatime: "other")
    assert_enqueued_with(job: ShipsDoubleClaimFloorJob) do
      Ships::Submit.call(project: other, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/other", demo_url: "https://example.com/other"), submit: true)
    end
    Flipper.disable(:double_claim_floor)
    third = make_project(@admin, name: "Third", hackatime: "third")
    code(@admin, D[8], HOUR, hackatime: "third")
    assert_no_enqueued_jobs only: ShipsDoubleClaimFloorJob do
      Ships::Submit.call(project: third, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/third", demo_url: "https://example.com/third"), submit: true)
    end
  end

  test "the review page says what was left out, lifting needs a reason and puts the hours back, and the lifted record is not applied again" do
    @answer = [ record ]
    sign_in_admin
    get admin_ship_path(@ship)
    assert_response :success
    assert_equal 1, HackatimeNameFloor.count, "the page applied it"
    assert_select ".review-final__cutoff p", text: "13.9 h were approved in Tickets on Nov 8 for the same repository or link. Time up to Nov 8 is left out, so this ship counts 1 h (was 3 h)."
    assert_select ".review-final__blockers", count: 0
    assert_select ".review-final__cutoff[data-controller=reveal] button.btn.btn--sm[data-action='reveal#toggle']", text: "Undo"
    assert_select ".review-final__cutoff form.review-final__undo input[name=reason][required]", count: 1

    patch lift_cutoff_admin_ship_path(@ship), params: { reason: "" }
    assert_equal HOUR, @ship.reload.coded_seconds, "no reason, no undo"
    patch lift_cutoff_admin_ship_path(@ship), params: { reason: "A different game in the same repo" }
    @ship.reload
    assert_equal [ 3 * HOUR, D[7] ], [ @ship.coded_seconds, @ship.window_start_date ]
    assert_equal 3, @ship.daily_seconds.size
    assert AdminAuditEvent.exists?(action: "ship_double_claim_cutoff_lifted")
    assert_equal "A different game in the same repo", HackatimeNameFloor.sole.lifted_reason

    Rails.cache.clear
    assert_equal :none, Ships::DoubleClaimFloor.call(@ship).status, "staff said it is wrong, so it is not applied again"
    assert_equal 3 * HOUR, @ship.reload.coded_seconds
  end

  test "the rake task's dry run writes nothing; APPLY=1 applies" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("unified:apply_double_claim_cutoffs")
    @answer = [ record ]
    task = Rake::Task["unified:apply_double_claim_cutoffs"]
    out, = capture_io { task.reenable; task.invoke }
    assert_match(/dry run/, out)
    assert_match(/ship #{@ship.id} submitted: #{RECORD} Tickets 2026-11-08 13\.9 h; 3 h -> 1 h/, out)
    assert_equal [ 3 * HOUR, 0 ], [ @ship.reload.coded_seconds, HackatimeNameFloor.count ]

    Rails.cache.clear
    ENV["APPLY"] = "1"
    out, = capture_io { task.reenable; task.invoke }
    assert_match(/ship #{@ship.id} recomputed 3 h -> 1 h/, out)
    assert_equal [ HOUR, 1 ], [ @ship.reload.coded_seconds, HackatimeNameFloor.count ]
  ensure
    ENV.delete("APPLY")
  end

  test "a ship that was already sent back only gets the cutoff stored, and the next window read honors it" do
    Ships::RequestChanges.call(ship: @ship, reviewer: @admin, todos: [ "Make the demo link open" ])
    assert_equal :floors_only, run_check(approved: "2026-11-08").status
    assert_equal D[9], Ships::Window.call(@project).start_date
    assert_equal HOUR, Ships::Window.call(@project).seconds
  end

  test "the boss bar's unshipped-hours query leaves the cutoff time out too" do
    Ships::RequestChanges.call(ship: @ship, reviewer: @admin, todos: [ "Make the demo link open" ])
    before = Bosses::Preview.sql_for(Ships::Config.current, Hours::Config.current)
    assert_match(/hackatime_name_floors/, before)
    sum = ->(sql) { ApplicationRecord.connection.select_value(sql).to_i }
    all = sum.call(before.sub("SELECT COALESCE(SUM(seconds), 0)::bigint AS total_seconds, COUNT(*)::bigint AS projects FROM per_project", "SELECT COALESCE(SUM(seconds), 0)::bigint FROM per_project"))
    floor!(cutoff: D[8], ship: @ship)
    cut = sum.call(Bosses::Preview.sql_for(Ships::Config.current, Hours::Config.current).sub("SELECT COALESCE(SUM(seconds), 0)::bigint AS total_seconds, COUNT(*)::bigint AS projects FROM per_project", "SELECT COALESCE(SUM(seconds), 0)::bigint FROM per_project"))
    assert_equal [ 3 * HOUR, HOUR ], [ all, cut ]
  end
end
