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

  def floor!(cutoff: D[8], name: "ToolTest", id: RECORD, user: @user)
    HackatimeNameFloor.create!(user: user, hackatime_project: name, cutoff_date: cutoff, cutoff_source: "approved_at", source_record_id: id, program: "Tickets", other_hours: 13.9)
  end

  def run_check(approved: "2026-11-08") = (@answer = [ record(approved: approved) ]).then { Rails.cache.clear; Ships::DoubleClaimFloor.call(@ship.reload) }

  def boss_seconds = Ship.boss_damaging.where(boss_id: @ship.boss_id).sum(Arel.sql(Bosses::Damage::SECONDS)).to_i

  test "flag off: nothing is found, stored or read, and the page is today's" do
    Flipper.disable(:double_claim_floor)
    @answer = [ record ]
    assert_equal :off, Ships::DoubleClaimFloor.call(@ship).status
    assert_equal 3 * HOUR, @ship.reload.coded_seconds
    assert_equal 0, HackatimeNameFloor.count
    floor!(cutoff: D[9]) # a stored row is ignored with the flag off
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
    assert_equal [ "ToolTest", D[8], "Tickets" ], [ floor.hackatime_project, floor.cutoff_date, floor.program ]
    change = ShipCutoffChange.sole
    assert_equal [ "recomputed", 3 * HOUR, HOUR ], [ change.outcome, change.seconds_before, change.seconds_after ]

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

  test "a refused lift and a refused AI coding change bring the page back showing what was typed" do
    @answer = [ record ]
    sign_in_admin
    get admin_ship_path(@ship)
    long = "x" * 201
    patch lift_cutoff_admin_ship_path(@ship), params: { reason: long, record_id: RECORD }
    follow_redirect!
    assert_select "form.review-final__undo input[name=reason][value=?]", long
    patch reviewer_ai_admin_ship_path(@ship), params: { reviewer_ai_hours: "99", reviewer_ai_reason: "Generated boilerplate" }
    follow_redirect!
    assert_response :success
    assert_select "input#ship-ai-reason[value=?]", "Generated boilerplate"
    assert_nil @ship.reload.reviewer_ai_hours

    get admin_ship_path(@ship)
    assert_select "input#ship-ai-reason[value=?]", "Generated boilerplate", count: 0
  end

  test "a multibyte paste in a refused lift or AI coding change still shows the refusal, not a 500" do
    @answer = [ record ]
    sign_in_admin
    get admin_ship_path(@ship)
    emoji = "\u{1F600}" * 5000
    patch lift_cutoff_admin_ship_path(@ship), params: { reason: emoji, record_id: emoji }
    assert_response :redirect
    follow_redirect!
    assert_response :success
    patch reviewer_ai_admin_ship_path(@ship), params: { reviewer_ai_hours: emoji, reviewer_ai_reason: emoji }
    assert_response :redirect
    follow_redirect!
    assert_response :success
    assert_select "[role=alert], .flash, .alert, .notice", minimum: 1
  end

  test "a very long paste in a refused lift or AI coding change is cut, so the cookie cannot overflow" do
    @answer = [ record ]
    sign_in_admin
    get admin_ship_path(@ship)
    long = "y" * 5000
    patch lift_cutoff_admin_ship_path(@ship), params: { reason: long, record_id: RECORD }
    assert_response :redirect
    follow_redirect!
    assert_response :success
    patch reviewer_ai_admin_ship_path(@ship), params: { reviewer_ai_hours: "99", reviewer_ai_reason: long }
    assert_response :redirect
    follow_redirect!
    assert_response :success
    assert_select "input#ship-ai-reason[value=?]", "y" * 300
  end

  test "the review page says what was left out, lifting needs a reason and puts the hours back, and the lifted record is not applied again" do
    @answer = [ record ]
    sign_in_admin
    get admin_ship_path(@ship)
    assert_response :success
    assert_equal 1, HackatimeNameFloor.count, "the page applied it"
    assert_select ".review-final__cutoff p", text: "13.9 h were approved in Tickets on Nov 8 for the same repository or link. Time up to Nov 8 is left out, so this ship counts 1 h (was 3 h)."
    assert_select ".review-final__blockers", count: 0
    assert_select ".review-final__cutoff[data-controller=reveal] button.btn[data-variant=cream][data-size=sm][data-action='reveal#toggle']", text: "Undo"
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

  test "the rake task says an emptied ship stays in the queue and opens on Reject, in the dry run and with APPLY=1" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("unified:apply_double_claim_cutoffs")
    @answer = [ record(approved: "2026-11-09") ]
    task = Rake::Task["unified:apply_double_claim_cutoffs"]
    out, = capture_io { task.reenable; task.invoke }
    assert_match(/ship #{@ship.id} submitted: .*nothing left: stays in the queue with a note, opens on Reject/, out)
    assert_no_match(/returned|sent back|held/, out)
    assert_equal "submitted", @ship.reload.status

    Rails.cache.clear
    ENV["APPLY"] = "1"
    out, = capture_io { task.reenable; task.invoke }
    assert_match(/ship #{@ship.id} nothing left \(the reviewer gets a note; the ship opens on Reject\)/, out)
    assert_no_match(/returned|sent back|held/, out)
    assert_equal "submitted", @ship.reload.status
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
    floor!(cutoff: D[8])
    cut = sum.call(Bosses::Preview.sql_for(Ships::Config.current, Hours::Config.current).sub("SELECT COALESCE(SUM(seconds), 0)::bigint AS total_seconds, COUNT(*)::bigint AS projects FROM per_project", "SELECT COALESCE(SUM(seconds), 0)::bigint FROM per_project"))
    assert_equal [ 3 * HOUR, HOUR ], [ all, cut ]
  end

  # --- round 2 ---

  # A second waiting ship of the same project (two are allowed): the late hour on Nov 9 and Nov 10, after the first ship was sent.
  def second_ship_on_same_name
    code(@user, D[9], HOUR, hackatime: "ToolTest")
    code(@user, D[10], HOUR, hackatime: "ToolTest")
    Ships::Submit.call(project: @project, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/tooltest", demo_url: "https://zanethedev.github.io/One-Thing"), submit: true)
  end

  test "A: a record with no approval date sets no cutoff, even though its created time is inside the window" do
    @answer = [ record(approved: nil) ]
    assert_equal :none, Ships::DoubleClaimFloor.call(@ship).status
    assert_equal [ 3 * HOUR, 0 ], [ @ship.reload.coded_seconds, HackatimeNameFloor.count ]
    assert_equal [ "double_claim" ], Ships::ApprovalBlockers.call(@ship).map(&:key), "the reviewer's own blocker stands"
  end

  test "B: two waiting ships of one person, one record: both are changed, both show the note, one Undo restores both" do
    second = second_ship_on_same_name
    assert_equal 2, Ship.where(user: @user, status: "submitted").count
    assert_equal [ 3 * HOUR, 2 * HOUR ], [ @ship.reload.coded_seconds, second.reload.coded_seconds ]
    assert_equal :empty, run_check(approved: "2026-11-10").status, "every day of the first ship is on or before the cutoff"
    assert_equal [ "submitted", "submitted" ], [ @ship.reload.status, second.reload.status ], "held for the reviewer, not sent back"
    assert_equal 2, ShipCutoffChange.live.count
    assert_equal 1, HackatimeNameFloor.count, "one record, one name, one row"

    result = Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game")
    assert_equal 1, result.count
    assert_equal 0, ShipCutoffChange.live.count
    assert_equal [ "submitted", "submitted" ], [ @ship.reload.status, second.reload.status ]
    assert_equal [ 3 * HOUR, 2 * HOUR ], [ @ship.coded_seconds, second.coded_seconds ]
  end

  test "B: the second ship is recomputed when only the first one triggers the check" do
    second = second_ship_on_same_name
    run_check(approved: "2026-11-08")
    assert_equal HOUR, @ship.reload.coded_seconds
    assert_equal 2 * HOUR, second.reload.coded_seconds, "the second ship is after the cutoff and keeps its hours"
    assert_empty ShipCutoffChange.live.where(ship_id: second.id), "an untouched ship has no change row"
  end

  test "C: the stored cutoff follows the record's approval date and never touches an approved ship" do
    run_check(approved: "2026-11-08")
    assert_equal HOUR, @ship.reload.coded_seconds
    run_check(approved: "2026-11-09")
    assert_equal D[9], HackatimeNameFloor.sole.cutoff_date, "the row follows the record"
    assert_equal [ "submitted", 0 ], [ @ship.reload.status, ShipCutoffChange.sole.seconds_after ]
    assert_equal 1, HackatimeNameFloor.count
  end

  test "C: an approved ship is never rewritten" do
    @ship.update_columns(status: "approved", approved_seconds: 3 * HOUR, reviewer_id: @admin.id, reviewed_at: Time.current)
    assert_equal :skipped, run_check(approved: "2026-11-08").status
    assert_equal 3 * HOUR, @ship.reload.coded_seconds
  end

  test "D: hours recorded after the ship was sent do not change the recomputed numbers" do
    code(@user, D[9], HOUR, hackatime: "ToolTest") # a later sync of the same day
    run_check(approved: "2026-11-08")
    assert_equal HOUR, @ship.reload.coded_seconds
  end

  test "D: a ship whose stored numbers cannot be reproduced is left alone and the reviewer blocker stands" do
    @ship.update_columns(coded_seconds: 5 * HOUR, daily_seconds: { "2026-11-07" => 5 * HOUR })
    result = run_check(approved: "2026-11-08")
    assert_equal [ 5 * HOUR, D[7] ], [ @ship.reload.coded_seconds, @ship.window_start_date ]
    assert_equal :unreproducible, result.status
    assert_equal "unreproducible", ShipCutoffChange.sole.outcome
    sign_in_admin
    get admin_ship_path(@ship)
    assert_select ".review-final__cutoff p", text: /could not be recalculated automatically/
  end

  test "D: a negative adjustment before the ship was sent is replayed exactly, and a floored name still reproduces" do
    HourEntry.create!(user: @user, local_date: D[9], seconds: -1800, source: "adjustment", note: "test", hackatime_project: "ToolTest", idempotency_key: SecureRandom.hex(8), recorded_at: 1.minute.ago)
    @ship.update_columns(submitted_at: Time.current)
    replayed = Ships::Window.replay(@ship, floors: {})
    assert_equal 3 * HOUR - 1800, replayed.values.sum
    assert_equal HOUR - 1800, Ships::Window.replay(@ship, floors: { "ToolTest" => D[9] }).values.sum, "the floored day keeps its net of the adjustment"
  end

  test "D: the previous ship's last date is cut at its submit time in the replay" do
    code(@user, D[9], HOUR, hackatime: "ToolTest") # recorded after the first ship was sent
    code(@user, D[10], HOUR, hackatime: "ToolTest")
    second = Ships::Submit.call(project: @project, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/tooltest", demo_url: "https://zanethedev.github.io/One-Thing"), submit: true)
    assert_equal second.daily_seconds_by_date, Ships::Window.replay(second, floors: {}), "the replay reproduces what the window froze"
    assert_equal @ship.daily_seconds_by_date, Ships::Window.replay(@ship, floors: {})
  end

  test "E: a ship whose boss has fallen keeps its boss accounting when it is recomputed and when nothing is left" do
    Boss.where(id: @ship.boss_id).update_all(defeated_at: Time.current, ended_at: Time.current)
    defeated_at = Boss.find(@ship.boss_id).defeated_at
    hit = @ship.reload.boss_hit_seconds
    run_check(approved: "2026-11-08")
    @ship.reload
    assert_equal [ HOUR, hit ], [ @ship.coded_seconds, [ @ship.boss_hit_seconds, hit ].max ]
    assert_operator @ship.boss_hit_seconds, :<=, hit
    assert_equal defeated_at.to_i, Boss.find(@ship.boss_id).defeated_at.to_i

    Rails.cache.clear
    @answer = [ record(approved: "2026-11-09") ]
    assert_equal :empty, Ships::DoubleClaimFloor.call(@ship.reload).status
    assert_equal "submitted", @ship.reload.status
    assert_equal [ hit, 3 * HOUR ], [ @ship.boss_hit_seconds, @ship.coded_seconds ], "nothing is rewritten on a ship the cutoff empties"
    assert_equal defeated_at.to_i, Boss.find(@ship.boss_id).defeated_at.to_i
  end

  test "F: the lift runs inside one transaction and announces afterwards; Undo is refused while another reviewer holds the claim" do
    run_check(approved: "2026-11-08")
    sign_in_admin
    holder = User.create!(hca_uid: "holder-#{SecureRandom.hex(3)}")
    @ship.update_columns(claimed_by_id: holder.id, claimed_at: Time.current)
    patch lift_cutoff_admin_ship_path(@ship), params: { reason: "Different game" }
    assert_response :unprocessable_content
    assert_equal HOUR, @ship.reload.coded_seconds, "nothing changed"
    assert_equal 1, ShipCutoffChange.live.count
  end

  test "G: with the flag off the boss query never mentions the floor table, and a missing table does not raise" do
    Flipper.disable(:double_claim_floor)
    assert_no_match(/hackatime_name_floors/, Bosses::Preview.sql_for(Ships::Config.current, Hours::Config.current))
    Flipper.enable(:double_claim_floor)
    stub_method(HackatimeNameFloor, :table_ready?, ->(*) { false }) do
      assert_equal({}, HackatimeNameFloor.counts_from(@user.id, [ "ToolTest" ]))
      assert_no_match(/hackatime_name_floors/, Bosses::Preview.sql_for(Ships::Config.current, Hours::Config.current))
      assert_equal :off, Ships::DoubleClaimFloor.call(@ship).status
    end
  end

  test "G: a queue failure never errors the submit" do
    other = make_project(@admin, name: "Other", hackatime: "other")
    code(@admin, D[8], HOUR, hackatime: "other")
    stub_method(ShipsDoubleClaimFloorJob, :perform_later, ->(*) { raise "queue down" }) do
      ship = Ships::Submit.call(project: other, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/other", demo_url: "https://example.com/other"), submit: true)
      assert ship.status_submitted?
    end
  end

  test "H: the dry run leaves no verdict in the cache" do
    @answer = [ record ]
    Rails.cache.clear
    plan = Ships::DoubleClaimFloor.plan(@ship)
    assert_equal [ [ @ship.id, 3 * HOUR, HOUR, :recomputed ] ], plan[:ships].map { |entry| [ entry[:ship].id, entry[:before], entry[:after], entry[:status] ] }
    @answer = []
    assert_equal :none, Ships::DoubleClaimFloor.call(@ship).status, "a cached verdict from the dry run would still say there is a record"
  end

  test "J: hours a cutoff leaves out are their own stage, and the stages add up" do
    run_check(approved: "2026-11-08")
    stages = Hours::Stages.call
    assert_operator stages.elsewhere, :>=, 2 * HOUR
    assert_equal 0, Hours::Stages.call.elsewhere - stages.elsewhere
  end

  test "K: the approval date is a plain calendar date, so the cutoff is exactly that day" do
    assert_equal D[8], Ships::DoubleClaimFloor.cutoff_date(Struct.new(:approved_at).new("2026-11-08"))
    assert_nil Ships::DoubleClaimFloor.cutoff_date(Struct.new(:approved_at).new(nil))
  end

  test "approving a number above the new total fails cleanly, and the controller says so" do
    run_check(approved: "2026-11-08")
    sign_in_admin
    patch approve_admin_ship_path(@ship), params: { approved_hours: "3" }
    assert_response :unprocessable_content
    assert_equal "submitted", @ship.reload.status
    assert_match(/hours coded/, response.body)
  end

  test "the page fallback and the job racing each other change nothing more" do
    @answer = [ record ]
    sign_in_admin
    get admin_ship_path(@ship)
    after = @ship.reload.attributes.slice("coded_seconds", "daily_seconds", "window_start_date")
    Rails.cache.clear
    ShipsDoubleClaimFloorJob.perform_now(@ship.id)
    assert_equal after, @ship.reload.attributes.slice("coded_seconds", "daily_seconds", "window_start_date")
    assert_equal 1, HackatimeNameFloor.count
    assert_equal 1, ShipCutoffChange.count
  end

  test "R14: a ship a second record empties holds its ORIGINAL numbers, and Undo in either order ends with them" do
    first = record(approved: "2026-11-07")
    second = record(approved: "2026-11-09", id: second_record)
    originals = [ 3 * HOUR, D[7], D[9] ]
    @answer = [ first ]
    Rails.cache.clear
    Ships::DoubleClaimFloor.call(@ship.reload)
    assert_equal [ 2 * HOUR, D[8] ], [ @ship.reload.coded_seconds, @ship.window_start_date ]
    @answer = [ first, second ]
    Rails.cache.clear
    assert_equal :empty, Ships::DoubleClaimFloor.call(@ship.reload).status
    assert_equal originals, [ @ship.reload.coded_seconds, @ship.window_start_date, @ship.window_end_date ], "left with its original numbers, not the partial ones"
    change = ShipCutoffChange.live.sole
    assert_equal [ "empty", 3 * HOUR ], [ change.outcome, change.snapshot["coded_seconds"] ]

    Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game", record_id: second_record)
    assert_equal [ 2 * HOUR, D[8] ], [ @ship.reload.coded_seconds, @ship.window_start_date ], "R1 still cuts the first day"
    Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game", record_id: RECORD)
    assert_equal originals, [ @ship.reload.coded_seconds, @ship.window_start_date, @ship.window_end_date ]
    assert_equal({ "2026-11-07" => HOUR, "2026-11-08" => HOUR, "2026-11-09" => HOUR }, @ship.daily_seconds)
    assert_equal 0, ShipCutoffChange.live.count
  end

  test "R14: the other order, R1 first then R2, ends with the original numbers too" do
    first = record(approved: "2026-11-07")
    second = record(approved: "2026-11-09", id: second_record)
    @answer = [ first ]
    Rails.cache.clear
    Ships::DoubleClaimFloor.call(@ship.reload)
    @answer = [ first, second ]
    Rails.cache.clear
    Ships::DoubleClaimFloor.call(@ship.reload)
    Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game", record_id: RECORD)
    assert_equal "empty", ShipCutoffChange.live.sole.outcome, "R2 still takes everything"
    assert_equal 3 * HOUR, @ship.reload.coded_seconds
    Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game", record_id: second_record)
    assert_equal [ 3 * HOUR, D[7], D[9] ], [ @ship.reload.coded_seconds, @ship.window_start_date, @ship.window_end_date ]
    assert_equal 0, ShipCutoffChange.live.count
  end

  test "R15: Undo is refused on an approved ship, its button is hidden, and a lift from a waiting ship leaves it as it is" do
    run_check(approved: "2026-11-08")
    sign_in_admin
    patch approve_admin_ship_path(@ship)
    assert_equal "approved", @ship.reload.status
    paid = [ @ship.coded_seconds, @ship.approved_seconds ]
    get admin_ship_path(@ship)
    assert_select ".review-final__cutoff", minimum: 1
    assert_select ".review-final__cutoff button", text: "Undo", count: 0
    assert_select "form[action=?]", lift_cutoff_admin_ship_path(@ship), count: 0
    patch lift_cutoff_admin_ship_path(@ship), params: { reason: "Different game" }
    follow_redirect!
    assert_match(/only for a ship that is waiting/, response.body)
    assert_equal 1, HackatimeNameFloor.standing.count

    code(@user, D[10], HOUR, hackatime: "ToolTest")
    waiting = Ships::Submit.call(project: @project, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/tooltest", demo_url: "https://zanethedev.github.io/One-Thing", tutorial_based: false), submit: true)
    Ships::DoubleClaimFloor.lift!(waiting, actor: @admin, reason: "Different game")
    assert_equal paid, [ @ship.reload.coded_seconds, @ship.approved_seconds ], "the approved ship is as it was"
    assert_equal "approved", @ship.status
  end

  test "R16: a record approved after today sets no cutoff and moves none" do
    @answer = [ record(approved: (Date.current + 1).iso8601) ]
    Rails.cache.clear
    assert_equal :none, Ships::DoubleClaimFloor.call(@ship.reload).status
    assert_equal 0, HackatimeNameFloor.count
    run_check(approved: "2026-11-08")
    run_check(approved: (Date.current + 3).iso8601)
    assert_equal D[8], HackatimeNameFloor.sole.cutoff_date, "a future date never moves a cutoff"
    assert_equal HOUR, @ship.reload.coded_seconds
    run_check(approved: Date.current.iso8601)
    assert_equal Date.current, HackatimeNameFloor.sole.cutoff_date, "today is allowed"
  end

  # ---- Round 4 ----

  def second_record = "recSECONDREC0000000"

  test "R2: a ship submitted under a standing cutoff still reproduces after a new record, a moved date and an Undo" do
    floor = floor!(cutoff: D[7], id: second_record)
    at = @ship.submitted_at - 1.hour
    floor.update_columns(created_at: at, date_history: [ { "date" => D[7].iso8601, "at" => at.utc.iso8601(6) } ])
    @ship.update_columns(coded_seconds: 2 * HOUR, daily_seconds: { D[8].iso8601 => HOUR, D[9].iso8601 => HOUR }, window_start_date: D[8])
    assert_equal :recomputed, run_check(approved: "2026-11-08").status, "a new record on top of the one it was submitted under"
    assert_equal HOUR, @ship.reload.coded_seconds
    run_check(approved: "2026-11-08")
    assert_equal :unchanged, Ships::DoubleClaimFloor.call(@ship.reload).status
    floor.update_columns(cutoff_date: D[7]) # the older record's date moves later: the stored snapshot still holds
    Rails.cache.clear
    @answer = [ record(approved: "2026-11-08") ]
    Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game", record_id: RECORD)
    assert_equal [ 2 * HOUR, "submitted" ], [ @ship.reload.coded_seconds, @ship.status ], "back to what it was submitted with, under the older record"
    assert_equal [], ShipCutoffChange.live.where(outcome: "unreproducible").to_a
  end

  test "R3: an unreproducible result never overwrites a live recomputed change, and Undo restores its snapshot" do
    run_check(approved: "2026-11-08")
    change = ShipCutoffChange.live.sole
    assert_equal "recomputed", change.outcome
    snapshot = change.snapshot
    ship = @ship.reload
    plan = Ships::DoubleClaimFloor::Plan.new(ship, :unreproducible, snapshot, nil, change)
    assert_nil Ships::DoubleClaimFloor.send(:write, plan, Time.current)
    assert_equal "recomputed", change.reload.outcome
    # The ledger moves under it (a negative adjustment before it was sent): it no longer replays, yet Undo puts the snapshot back.
    HourEntry.where(user: @user, local_date: D[7]).update_all(seconds: 1)
    Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game")
    assert_equal [ 3 * HOUR, D[7] ], [ @ship.reload.coded_seconds, @ship.window_start_date ]
  end

  test "R4: Undo lifts only the record the note names; the other record's cutoff stays" do
    @answer = [ record(approved: "2026-11-07", id: second_record), record(approved: "2026-11-08") ]
    Rails.cache.clear
    Ships::DoubleClaimFloor.call(@ship)
    assert_equal 2, HackatimeNameFloor.standing.count
    assert_equal HOUR, @ship.reload.coded_seconds
    notes = Ships::DoubleClaimFloor.notes(@ship)
    assert_equal [ RECORD, second_record ].sort, notes.map { |note| note[:record_id] }.sort
    Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game", record_id: RECORD)
    assert_equal [ second_record ], HackatimeNameFloor.standing.pluck(:source_record_id)
    assert_equal 2 * HOUR, @ship.reload.coded_seconds, "the other record still takes Nov 7 out"
    assert_equal [ second_record ], Ships::DoubleClaimFloor.notes(@ship).map { |note| note[:record_id] }
  end

  test "R5: a verdict that does not hold the record, or holds it without a date, never lifts its cutoff" do
    run_check(approved: "2026-11-08")
    assert_equal HOUR, @ship.reload.coded_seconds
    [ [], [ record(approved: nil) ] ].each do |answer|
      @answer = answer
      Rails.cache.clear
      Ships::DoubleClaimFloor.call(@ship.reload)
      row = HackatimeNameFloor.sole
      assert_equal [ false, D[8] ], [ row.lifted?, row.cutoff_date ]
      assert_equal HOUR, @ship.reload.coded_seconds
    end
    assert_not AdminAuditEvent.exists?(action: "ship_double_claim_cutoff_lifted")
  end

  test "R5: a second ship on another project that shares a name leaves the first project's cutoff alone" do
    run_check(approved: "2026-11-08")
    other = make_project(@user, name: "Other", hackatime: "Other")
    code(@user, D[11], HOUR, hackatime: "Other")
    elsewhere = Ships::Submit.call(project: other, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/other", demo_url: "https://zanethedev.github.io/Other"), submit: true)
    elsewhere.update_columns(hackatime_projects: [ "ToolTest" ]) # the person's names are shared across projects in the ledger
    @answer = [] # this ship's verdict holds no record at all
    Rails.cache.clear
    Ships::DoubleClaimFloor.call(elsewhere.reload)
    assert_not HackatimeNameFloor.sole.lifted?
    assert_equal [ HOUR, "submitted" ], [ @ship.reload.coded_seconds, @ship.status ]
    assert_equal 1, ShipCutoffChange.live.where(ship_id: @ship.id).count
  end

  test "R5: a later approval date moves the cutoff later and recomputes the waiting ship; an earlier one moves nothing" do
    run_check(approved: "2026-11-07")
    assert_equal [ 2 * HOUR, D[7] ], [ @ship.reload.coded_seconds, HackatimeNameFloor.sole.cutoff_date ]
    run_check(approved: "2026-11-08")
    assert_equal [ HOUR, D[8] ], [ @ship.reload.coded_seconds, HackatimeNameFloor.sole.cutoff_date ]
    assert_equal [ D[7].iso8601, D[8].iso8601 ], HackatimeNameFloor.sole.date_history.map { |entry| entry["date"] }, "the old date stays in the history"
    run_check(approved: "2026-11-07")
    assert_equal [ HOUR, D[8] ], [ @ship.reload.coded_seconds, HackatimeNameFloor.sole.cutoff_date ], "never earlier by itself"
    verdict_more = UnifiedYsws::DoubleClaim::Verdict.new(status: :checked, claims: [], recent: 0, reason: nil, more: true)
    stub_method(UnifiedYsws::DoubleClaim, :check, ->(*) { verdict_more }) { Ships::DoubleClaimFloor.call(@ship.reload) }
    assert_not HackatimeNameFloor.sole.lifted?
  end

  test "R5: a lifted row is not revived by a later check" do
    run_check(approved: "2026-11-08")
    Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game")
    lifted_at = HackatimeNameFloor.sole.lifted_at
    run_check(approved: "2026-11-09")
    row = HackatimeNameFloor.sole
    assert_equal [ lifted_at, D[8] ], [ row.lifted_at, row.cutoff_date ]
    assert_equal 3 * HOUR, @ship.reload.coded_seconds
  end

  test "R6: Undo of an emptied ship works with the flag off" do
    run_check(approved: "2026-11-09")
    assert_equal "empty", ShipCutoffChange.live.sole.outcome
    Flipper.disable(:double_claim_floor)
    sign_in_admin
    patch lift_cutoff_admin_ship_path(@ship), params: { reason: "Different game" }
    assert_equal [ "submitted", 0 ], [ @ship.reload.status, ShipCutoffChange.live.count ]
    assert_equal 0, HackatimeNameFloor.standing.count
  end

  test "R8: a busy boss chain is a friendly message on Undo, not an error" do
    run_check(approved: "2026-11-08")
    sign_in_admin
    busy = ->(*) { raise Bosses::Chain::Busy }
    stub_method(Bosses::Chain, :defeated?, busy) do
      patch lift_cutoff_admin_ship_path(@ship), params: { reason: "Different game" }
      assert_redirected_to admin_ship_path(@ship)
      assert_match(/busy/, flash[:alert])
    end
    assert_equal "submitted", @ship.reload.status
  end

  test "R8: Undo of a recomputed ship on a fallen boss leaves the boss accounting alone" do
    Boss.where(id: @ship.boss_id).update_all(defeated_at: Time.current, ended_at: Time.current)
    hit = @ship.reload.boss_hit_seconds
    run_check(approved: "2026-11-08")
    reduced = @ship.reload.boss_hit_seconds
    Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game")
    assert_equal reduced, @ship.reload.boss_hit_seconds, "a fallen boss's hit stands; only the hours come back"
    assert_equal 3 * HOUR, @ship.coded_seconds
    assert_operator reduced, :<=, hit
  end

  test "R10: the dry run lists every ship APPLY touches by the same plan, and a second APPLY changes nothing" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("unified:apply_double_claim_cutoffs")
    second = second_ship_on_same_name
    @answer = [ record(approved: "2026-11-09") ]
    task = Rake::Task["unified:apply_double_claim_cutoffs"]
    out, = capture_io { task.reenable; task.invoke }
    assert_match(/ship #{@ship.id} submitted: .*nothing left: stays in the queue with a note, opens on Reject/, out)
    assert_match(/ship #{second.id} submitted: .*2 h -> 1 h \(hours moved\)/, out, "the person's other waiting ship is listed too")
    assert_equal 1, out.scan(/ship #{second.id} /).size, "each ship once"
    assert_equal [ 0, "submitted", "submitted" ], [ HackatimeNameFloor.count, @ship.reload.status, second.reload.status ]

    messages = []
    subscription = ActiveSupport::Notifications.subscribe("ship_changes_needed.battletown") { |*, payload| messages << payload }
    ENV["APPLY"] = "1"
    Rails.cache.clear
    capture_io { task.reenable; task.invoke }
    assert_empty messages, "no player message for an emptied ship"
    assert_equal [ "empty", "recomputed" ], [ ShipCutoffChange.live.find_by(ship_id: @ship.id).outcome, ShipCutoffChange.live.find_by(ship_id: second.id).outcome ]
    before = [ @ship.reload.attributes, second.reload.attributes, ShipCutoffChange.pluck(:id, :updated_at), HackatimeNameFloor.pluck(:id, :updated_at) ]
    Rails.cache.clear
    out, = capture_io { task.reenable; task.invoke }
    assert_equal before, [ @ship.reload.attributes, second.reload.attributes, ShipCutoffChange.pluck(:id, :updated_at), HackatimeNameFloor.pluck(:id, :updated_at) ], "a second APPLY is a no-op"
  ensure
    ENV.delete("APPLY")
    ActiveSupport::Notifications.unsubscribe(subscription) if subscription
  end


  # ---- No hold, no "Send it back": a ship with nothing left opens on Reject; a ship with hours left clears the blocker ----

  def double_claim_default_values = css_select("[data-review-checklist-default-reject-value]").map { |node| node["data-review-checklist-default-reject-value"] }

  test "nothing left: the ship stays waiting with its numbers, nothing is sent, the double-claim blocker stands, and the review page opens on Reject" do
    messages = []
    subscription = ActiveSupport::Notifications.subscribe("ship_changes_needed.battletown") { |*, payload| messages << payload }
    assert_equal :empty, run_check(approved: "2026-11-09").status
    @ship.reload
    assert_equal [ "submitted", 3 * HOUR, D[7] ], [ @ship.status, @ship.coded_seconds, @ship.window_start_date ]
    assert_empty messages
    assert_empty @ship.review_todos.to_a
    assert_equal "empty", ShipCutoffChange.live.sole.outcome
    keys = Ships::ApprovalBlockers.call(@ship).map(&:key)
    assert_includes keys, "double_claim"
    assert_not_includes keys, "double_claim_held"

    sign_in_admin
    get admin_ship_path(@ship)
    assert_response :success
    assert_equal 1, double_claim_default_values.size, "the checklist opens on Reject"
    assert_match(/\ARejected:\n- Tickets approved 13\.9 hours on 11\/9\/2026/, double_claim_default_values.first)
    assert_select ".review-final__cutoff", minimum: 1
    assert_no_match(/Send it back/, response.body)
    assert_no_match(/waits for the reviewer|held for review/, response.body)
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription) if subscription
  end

  test "nothing left, then rejected: the cutoff stays, and the player's next ship counts only new time" do
    run_check(approved: "2026-11-09")
    sign_in_admin
    patch reject_admin_ship_path(@ship), params: { reason_note: "Double dipping: the same hours were approved in Tickets." }
    assert_equal "rejected", @ship.reload.status
    assert_equal 1, HackatimeNameFloor.standing.count
  end

  test "partly covered: only the hours after the approval count, the double-claim blocker clears on its own, and the review page does not open on Reject" do
    assert_equal :recomputed, run_check(approved: "2026-11-08").status
    @ship.reload
    assert_equal [ "submitted", HOUR, D[9] ], [ @ship.status, @ship.coded_seconds, @ship.window_start_date ]
    keys = Ships::ApprovalBlockers.call(@ship).map(&:key)
    assert_not_includes keys, "double_claim"
    assert_not_includes keys, "double_claim_held"

    sign_in_admin
    get admin_ship_path(@ship)
    assert_response :success
    assert_empty double_claim_default_values
    assert_select ".review-final__cutoff", minimum: 1
  end

  test "after a cutoff, the same person's record approved before the window is a note: the originality check gives no automatic No" do
    assert_equal :recomputed, run_check(approved: "2026-11-08").status
    @ship.reload
    assert_equal D[9], @ship.window_start_date
    Rails.cache.clear
    result = Ships::Originality.call(@ship, info: { fork: false })
    assert_equal [ "clear", [] ], [ result[:status], result[:flags] ]
    assert_match(/\AContinued project: already in the Unified YSWS DB from Tickets \(approved 2026-11-08, 13\.9 h\)\. This ship counts only 2026-11-09 to 2026-11-09, after that record/, result[:notes].first)
    assert_no_match(/example\.com/, result.to_json)
  end
end
