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

  test "nothing left: the ship goes back with the one to-do, hits no boss, pays nothing, and the next ship counts only new time" do
    automatic_return_on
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
    automatic_return_on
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

    # Its change no longer live (as when staff lifted it): the ordinary changes-needed page is back.
    ShipCutoffChange.live.update_all(restored_at: Time.current)
    assert_not Ships::DoubleClaimFloor.returned?(@ship)
    get ship_path(@ship)
    assert_select ".ship-result", text: /A reviewer asked for this/
    assert_select "a", text: "Fix and ship again"
  end

  test "the DM and the email of a ship the cutoff returned leave out the ship-again line and the button" do
    automatic_return_on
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

  test "the rake task says an emptied ship is held for review, in the dry run and with APPLY=1" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("unified:apply_double_claim_cutoffs")
    @answer = [ record(approved: "2026-11-09") ]
    task = Rake::Task["unified:apply_double_claim_cutoffs"]
    out, = capture_io { task.reenable; task.invoke }
    assert_match(/ship #{@ship.id} submitted: .*nothing left: held for review/, out)
    assert_no_match(/returned/, out)
    assert_equal "submitted", @ship.reload.status

    Rails.cache.clear
    ENV["APPLY"] = "1"
    out, = capture_io { task.reenable; task.invoke }
    assert_match(/ship #{@ship.id} held for review/, out)
    assert_no_match(/returned/, out)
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

  test "B: two waiting ships of one person, one record: both are held, both show the note, one Undo restores both" do
    second = second_ship_on_same_name
    assert_equal 2, Ship.where(user: @user, status: "submitted").count
    assert_equal [ 3 * HOUR, 2 * HOUR ], [ @ship.reload.coded_seconds, second.reload.coded_seconds ]
    assert_equal :empty_pending, run_check(approved: "2026-11-10").status, "every day of the first ship is on or before the cutoff"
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
    automatic_return_on
    run_check(approved: "2026-11-08")
    assert_equal HOUR, @ship.reload.coded_seconds
    run_check(approved: "2026-11-09")
    assert_equal D[9], HackatimeNameFloor.sole.cutoff_date, "the row follows the record"
    assert_equal [ "changes_needed", 0 ], [ @ship.reload.status, ShipCutoffChange.sole.seconds_after ]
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

  test "E: a ship whose boss has fallen keeps its boss accounting when it is recomputed and when it is returned" do
    automatic_return_on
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
    assert_equal :returned, Ships::DoubleClaimFloor.call(@ship.reload).status
    assert @ship.reload.boss_counted, "the fallen boss's hours stay spent on it"
    assert_equal defeated_at.to_i, Boss.find(@ship.boss_id).defeated_at.to_i
  end

  test "E: a live boss loses the hit when the ship is returned, and the return stays: Undo is refused" do
    automatic_return_on
    run_check(approved: "2026-11-09")
    assert_not @ship.reload.boss_counted
    error = assert_raises(ArgumentError) { Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game") }
    assert_match(/stays sent back/, error.message)
    @ship.reload
    assert_equal [ "changes_needed", false ], [ @ship.status, @ship.hours_spent ]
    assert_equal 1, HackatimeNameFloor.standing.count
    assert Ships::DoubleClaimFloor.returned?(@ship)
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

  test "F: a POST to lift on a returned ship is refused with a plain line and changes nothing" do
    automatic_return_on
    run_check(approved: "2026-11-09")
    sign_in_admin
    patch lift_cutoff_admin_ship_path(@ship), params: { reason: "Different game" }
    follow_redirect!
    assert_match(/stays sent back/, response.body)
    assert_equal "changes_needed", @ship.reload.status
    assert_equal 1, HackatimeNameFloor.standing.count
    assert Ships::DoubleClaimFloor.returned?(@ship)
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

  test "I: by default, an emptied ship waits and the reviewer sends it back with one button" do
    begin
      assert_equal :empty_pending, run_check(approved: "2026-11-09").status
      assert_equal "submitted", @ship.reload.status
      sign_in_admin
      get admin_ship_path(@ship)
      assert_select ".review-final__return button, .review-final__return input[type=submit]", minimum: 1
      patch return_cutoff_admin_ship_path(@ship)
      assert_equal "changes_needed", @ship.reload.status
      assert Ships::DoubleClaimFloor.returned?(@ship)
    end
  end

  test "I: with automatic return switched on, the same case returns the ship by itself" do
    automatic_return_on
    assert_equal :returned, run_check(approved: "2026-11-09").status
    assert_equal "changes_needed", @ship.reload.status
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

  test "a cutoff return asks nothing to fix: the dashboard has no fix step or box, Projects has no fix line, the ship form has no tick line; an ordinary changes-needed ship is unchanged" do
    automatic_return_on
    run_check(approved: "2026-11-09")
    sign_in_as_player
    get dashboard_path
    assert_response :success
    assert_select ".changes-todos", count: 0
    assert_no_match(/Your ship needs changes/, response.body)
    assert_no_match(/Fix and ship again/, response.body)
    get projects_path
    assert_no_match(/Fix and ship again/, response.body)
    get edit_project_path(@project)
    assert_select ".project__ships-fix", count: 0
    assert_no_match(/A reviewer asked for changes to a ship/, response.body)
    get new_project_ship_path(@project, from: @ship.id)
    assert_response :success
    assert_select ".reviewer-notes", count: 0
    assert_no_match(/Tick what the reviewer asked/, response.body)

    ShipCutoffChange.live.update_all(restored_at: Time.current)
    @ship.update_columns(review_todos: [ "Make the demo link open" ], rejection_reason: "Make the demo link open")
    get dashboard_path
    assert_select ".changes-todos__title", text: "Changes from your reviewer"
    assert_select ".changes-todos input[type=checkbox]", minimum: 1
    get edit_project_path(@project)
    assert_select ".project__ships-reason", text: "A reviewer asked for:"
  end

  test "an earlier ship the cutoff returned is not shown as something a reviewer asked for" do
    automatic_return_on
    code(@user, D[10], HOUR, hackatime: "ToolTest")
    run_check(approved: "2026-11-09")
    second = Ships::Submit.call(project: @project, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/tooltest", demo_url: "https://zanethedev.github.io/One-Thing", tutorial_based: false), submit: true)
    assert_equal "changes_needed", @ship.reload.status
    assert_empty Ships::ReviewContext.new(second).checklist.select { |check| check.group == "Last time you asked for" }
  end

  test "R13: a held ship cannot be approved, with or without a typed reason; Undo or Send it back first" do
    run_check(approved: "2026-11-09")
    assert_equal "empty_pending", ShipCutoffChange.live.sole.outcome
    blocker = Ships::ApprovalBlockers.call(@ship).find { |item| item.key == "double_claim_held" }
    assert blocker
    assert_not blocker.overridable
    sign_in_admin
    patch approve_admin_ship_path(@ship), params: { approved_hours: "3", overrides: { double_claim_held: "I know", double_claim: "I know" } }
    assert_equal "submitted", @ship.reload.status, "no typed reason lifts it"
    assert_raises(Ships::Approve::Invalid) { Ships::Approve.call(ship: @ship, reviewer: @admin, approved_seconds: 3 * HOUR, confirmed_quest_ids: [], overrides: { "double_claim_held" => "x" }) }
    assert_equal "submitted", @ship.reload.status
    Ships::DoubleClaimFloor.lift!(@ship, actor: @admin, reason: "Different game")
    assert_nil Ships::ApprovalBlockers.call(@ship).find { |item| item.key == "double_claim_held" }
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
    assert_equal :empty_pending, Ships::DoubleClaimFloor.call(@ship.reload).status
    assert_equal originals, [ @ship.reload.coded_seconds, @ship.window_start_date, @ship.window_end_date ], "held with its original numbers, not the partial ones"
    change = ShipCutoffChange.live.sole
    assert_equal [ "empty_pending", 3 * HOUR ], [ change.outcome, change.snapshot["coded_seconds"] ]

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
    assert_equal "empty_pending", ShipCutoffChange.live.sole.outcome, "R2 still takes everything"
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

  test "R1: a returned ship keeps its note as plain information, with no Undo" do
    automatic_return_on
    run_check(approved: "2026-11-09")
    assert_equal "changes_needed", @ship.reload.status
    sign_in_admin
    get admin_ship_path(@ship)
    assert_response :success
    assert_select ".review-final__cutoff", minimum: 1
    assert_select ".review-final__cutoff button", text: "Undo", count: 0
    assert_select "form[action=?]", lift_cutoff_admin_ship_path(@ship), count: 0
  end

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

  test "R6: returned? is behind the table, not the flag; notes stay with the flag off" do
    automatic_return_on
    run_check(approved: "2026-11-09")
    Flipper.disable(:double_claim_floor)
    assert Ships::DoubleClaimFloor.returned?(@ship.reload)
    assert_equal 1, Ships::DoubleClaimFloor.notes(@ship).size
    sign_in_admin
    get admin_ship_path(@ship)
    assert_select ".review-final__cutoff", minimum: 1
    stub_method(HackatimeNameFloor, :table_ready?, -> { false }) do
      assert_not Ships::DoubleClaimFloor.returned?(@ship)
      assert_empty Ships::DoubleClaimFloor.notes(@ship)
    end
  end

  test "R6: Undo of a held ship works with the flag off" do
    run_check(approved: "2026-11-09")
    assert_equal "empty_pending", ShipCutoffChange.live.sole.outcome
    Flipper.disable(:double_claim_floor)
    sign_in_admin
    patch lift_cutoff_admin_ship_path(@ship), params: { reason: "Different game" }
    assert_equal [ "submitted", 0 ], [ @ship.reload.status, ShipCutoffChange.live.count ]
    assert_equal 0, HackatimeNameFloor.standing.count
  end

  test "R11: the dashboard reads a cutoff return as no fix ship: the bar asks GitHub, the summary says no reviewer asked, an ordinary one is unchanged" do
    automatic_return_on
    run_check(approved: "2026-11-09")
    presenter = Dashboard::Presenter.new(user: @user)
    ship = presenter.project.ship
    assert_equal [ true, nil ], [ ship.cutoff_returned, ship.fix_status ]
    assert_not_equal "This ship needs changes before it can be approved.", ship.message
    assert_not_equal :skipped, Dashboard::ShipBar.send(:commits_for, presenter, presenter.project).first

    ShipCutoffChange.live.update_all(restored_at: Time.current)
    @ship.update_columns(review_todos: [ "Make the demo link open" ], rejection_reason: "Make the demo link open")
    presenter = Dashboard::Presenter.new(user: @user)
    ship = presenter.project.ship
    assert_equal [ false, "changes_needed", "This ship needs changes before it can be approved." ], [ ship.cutoff_returned, ship.fix_status, ship.message ]
    assert_equal :skipped, Dashboard::ShipBar.send(:commits_for, presenter, presenter.project).first
  end

  test "R12: a newer cutoff return does not hide an older ship's unanswered to-dos" do
    code(@user, D[10], HOUR, hackatime: "ToolTest")
    @ship.update_columns(status: "changes_needed", review_todos: [ "Make the demo link open" ], rejection_reason: "Make the demo link open", reviewed_at: 1.hour.from_now, hours_spent: true)
    newer = Ships::Submit.call(project: @project, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/tooltest", demo_url: "https://zanethedev.github.io/One-Thing", tutorial_based: false), submit: true)
    newer.update_columns(status: "changes_needed", review_todos: [ "Standard" ], rejection_reason: "Standard", reviewed_at: Time.current)
    ShipCutoffChange.create!(ship_id: newer.id, user_id: @user.id, outcome: "returned", snapshot: {}, seconds_before: HOUR, seconds_after: 0)
    assert Ships::DoubleClaimFloor.returned?(newer.reload)
    sign_in_as_player
    get new_project_ship_path(@project)
    assert_response :success
    assert_select ".reviewer-notes", minimum: 1
    assert_match(/Make the demo link open/, response.body)
  end

  test "R8: a busy boss chain is a friendly message on Undo and on Send it back, not an error" do
    run_check(approved: "2026-11-09")
    sign_in_admin
    busy = ->(*) { raise Bosses::Chain::Busy }
    stub_method(Bosses::Chain, :defeated?, busy) do
      patch return_cutoff_admin_ship_path(@ship)
      assert_redirected_to admin_ship_path(@ship)
      assert_match(/busy/, flash[:alert])
      patch lift_cutoff_admin_ship_path(@ship), params: { reason: "Different game" }
      assert_redirected_to admin_ship_path(@ship)
      assert_match(/busy/, flash[:alert])
    end
    assert_equal "submitted", @ship.reload.status
  end

  test "R8: Send it back makes the reviewer the ship's reviewer, releases the claim, and tells the player only after commit" do
    run_check(approved: "2026-11-09")
    sign_in_admin
    @ship.update_columns(claimed_by_id: @admin.id, claimed_at: Time.current)
    baseline = ActiveRecord::Base.connection.open_transactions
    depths = []
    subscription = ActiveSupport::Notifications.subscribe("ship_changes_needed.battletown") { depths << ActiveRecord::Base.connection.open_transactions }
    patch return_cutoff_admin_ship_path(@ship)
    ActiveSupport::Notifications.unsubscribe(subscription)
    @ship.reload
    assert_equal [ "changes_needed", @admin.id, nil ], [ @ship.status, @ship.reviewer_id, @ship.claimed_by_id ]
    assert_equal [ baseline ], depths, "the notification fires outside the controller's transaction"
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

  test "R9: a legacy ship that no longer validates is still sent back, never aborting the run" do
    automatic_return_on
    Ship.class_eval { def legacy_probe = errors.add(:base, "an old link") }
    Ship.validate :legacy_probe
    assert_not @ship.reload.valid?, "the legacy ship no longer validates"
    assert_equal :returned, run_check(approved: "2026-11-09").status
    assert_equal "changes_needed", @ship.reload.status
  ensure
    Ship.skip_callback(:validate, :legacy_probe)
  end

  test "R10: the dry run lists every ship APPLY touches by the same plan, and a second APPLY changes nothing" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("unified:apply_double_claim_cutoffs")
    second = second_ship_on_same_name
    @answer = [ record(approved: "2026-11-09") ]
    task = Rake::Task["unified:apply_double_claim_cutoffs"]
    out, = capture_io { task.reenable; task.invoke }
    assert_match(/ship #{@ship.id} submitted: .*nothing left: held for review/, out)
    assert_match(/ship #{second.id} submitted: .*2 h -> 1 h \(hours moved\)/, out, "the person's other waiting ship is listed too")
    assert_equal 1, out.scan(/ship #{second.id} /).size, "each ship once"
    assert_equal [ 0, "submitted", "submitted" ], [ HackatimeNameFloor.count, @ship.reload.status, second.reload.status ]

    messages = []
    subscription = ActiveSupport::Notifications.subscribe("ship_changes_needed.battletown") { |*, payload| messages << payload }
    ENV["APPLY"] = "1"
    Rails.cache.clear
    capture_io { task.reenable; task.invoke }
    assert_empty messages, "no player message for a held ship"
    assert_equal [ "empty_pending", "recomputed" ], [ ShipCutoffChange.live.find_by(ship_id: @ship.id).outcome, ShipCutoffChange.live.find_by(ship_id: second.id).outcome ]
    before = [ @ship.reload.attributes, second.reload.attributes, ShipCutoffChange.pluck(:id, :updated_at), HackatimeNameFloor.pluck(:id, :updated_at) ]
    Rails.cache.clear
    out, = capture_io { task.reenable; task.invoke }
    assert_equal before, [ @ship.reload.attributes, second.reload.attributes, ShipCutoffChange.pluck(:id, :updated_at), HackatimeNameFloor.pluck(:id, :updated_at) ], "a second APPLY is a no-op"
  ensure
    ENV.delete("APPLY")
    ActiveSupport::Notifications.unsubscribe(subscription) if subscription
  end

  # The default holds an emptied ship for the reviewer; tests of the returned path switch the constant on and it is put back after the test.
  def automatic_return_on
    old = Ships::DoubleClaimFloor::AUTO_RETURN_WHEN_EMPTY
    Ships::DoubleClaimFloor.send(:remove_const, :AUTO_RETURN_WHEN_EMPTY)
    Ships::DoubleClaimFloor.const_set(:AUTO_RETURN_WHEN_EMPTY, true)
    @auto_return_was = old
  end

  teardown do
    next unless defined?(@auto_return_was)

    Ships::DoubleClaimFloor.send(:remove_const, :AUTO_RETURN_WHEN_EMPTY)
    Ships::DoubleClaimFloor.const_set(:AUTO_RETURN_WHEN_EMPTY, @auto_return_was)
  end
end
