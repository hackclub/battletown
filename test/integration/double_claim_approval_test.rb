require "test_helper"
require_relative "../support/ships_test_support"

# A reviewer approving a ship whose time another program may already have paid for (UnifiedYsws::DoubleClaim through Ships::ApprovalBlockers): the blocker
# on the review page, the approval refused without a typed reason and accepted with one that is kept and audited, and an outage that breaks nothing. The
# Unified search itself is injected (the stand-in server is exercised in test/services/unified_ysws/double_claim_test.rb).
class DoubleClaimApprovalTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  PLAYER_EMAIL = "zane.example@example.com".freeze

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
    @searches = []
    @answer = []
    UnifiedYsws::DoubleClaim.searcher = ->(_ship, email) { @searches << email && @answer.then { |records| records.respond_to?(:call) ? records.call : records } }
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @ship = Ships::Submit.call(project: @project, attributes: ship_attrs(repo_url: "https://github.com/zanethedev/tooltest", demo_url: "https://zanethedev.github.io/One-Thing", tutorial_based: false), submit: true)
  end

  teardown do
    Rails.cache = @was_cache
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def sign_in_admin
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @admin.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  # What the Unified table holds for ship 21's player: the other program's record (a different repository, the same playable link).
  def scraps_record(approved: "2026-12-14", **fields)
    { "id" => "recSCRAPSV20000000", "createdTime" => "2026-12-14T10:00:00.000Z",
      "fields" => { @config.field(:code_url) => "https://github.com/zanethedev/One-Thing", @config.field(:playable_url) => "https://zanethedev.github.io/One-Thing/",
                    @config.field(:program) => [ "recSCRAPSV20000000" ], @config.field(:program_name) => "Scraps v2", @config.field(:approved_at) => approved,
                    @config.field(:hours) => 5.3, @config.field(:email) => PLAYER_EMAIL }.merge(fields) }
  end

  test "ship 21: the review page names the record with a link, approval is refused without a reason, and accepted with one that is kept and audited; one search in all" do
    @answer = [ scraps_record ]
    sign_in_admin

    get admin_ship_path(@ship)
    assert_response :success
    assert_select ".review-final__blockers .field[data-overridable=true] p", text: /Scraps v2 approved 5\.3 hours on 12\/14\/2026 for the same playable link, after this ship's window began \(11\/7\/2026\), so the same time may already be paid for\./
    assert_select ".review-final__blockers a[href=?]", "https://airtable.com/#{@config.base_id}/#{@config.table_id}/recSCRAPSV20000000", text: "Scraps v2 record in Airtable"
    assert_select ".review-final__blockers input[name='overrides[double_claim]']"

    patch approve_admin_ship_path(@ship)
    assert_response :unprocessable_content
    assert_equal "submitted", @ship.reload.status
    patch approve_admin_ship_path(@ship), params: { overrides: { double_claim: "Scraps v2 paid the art, this ship is the code" } }
    assert_equal "approved", @ship.reload.status
    assert_equal({ "double_claim" => "Scraps v2 paid the art, this ship is the code" }, @ship.approval_overrides)
    assert AdminAuditEvent.exists?(action: "ship_approval_overridden")
    assert_equal [ PLAYER_EMAIL ], @searches, "the page, the refused approval and the approval made one Airtable search between them"
  end

  test "a ship with no other-program record in its window has no blocker and approves without a reason" do
    @answer = [ scraps_record(approved: "2026-11-06") ]
    sign_in_admin

    get admin_ship_path(@ship)
    assert_select ".review-final__blockers", count: 0
    patch approve_admin_ship_path(@ship)
    assert_equal "approved", @ship.reload.status
    assert_empty @ship.approval_overrides
  end

  test "the same person whose record names the Hackatime project blocks too, while an unrelated record of theirs does not" do
    @answer = [ scraps_record(@config.field(:code_url) => nil, @config.field(:playable_url) => nil, @config.field(:description) => "Made with TOOLTEST", @config.field(:hours) => 2) ]
    assert_equal [ "double_claim" ], Ships::ApprovalBlockers.call(@ship).map(&:key)
    assert_match(/for the same person, whose record names the Hackatime project ToolTest/, Ships::ApprovalBlockers.call(@ship).sole.message)

    Rails.cache.clear
    @answer = [ scraps_record(@config.field(:code_url) => nil, @config.field(:playable_url) => nil, @config.field(:description) => "A frog game") ]
    assert_empty Ships::ApprovalBlockers.call(@ship)
  end

  test "an Airtable outage does not break the review page or the approval: it is a blocker a typed reason lifts, and nothing is thrown" do
    @answer = -> { raise Airtable::Error::Timeout }
    sign_in_admin

    get admin_ship_path(@ship)
    assert_response :success
    assert_select ".review-final__blockers .field p", text: "The Unified YSWS DB could not be checked for an earlier claim on this work. Try again, or type a reason to approve anyway."
    patch approve_admin_ship_path(@ship)
    assert_response :unprocessable_content
    assert_equal "submitted", @ship.reload.status
    patch approve_admin_ship_path(@ship), params: { overrides: { double_claim_unchecked: "Checked by hand in Airtable, nothing there" } }
    assert_equal "approved", @ship.reload.status
    assert_equal({ "double_claim_unchecked" => "Checked by hand in Airtable, nothing there" }, @ship.approval_overrides)
  end

  test "the activity JSON carries the originality line for the possible double claim and the information-only note" do
    @answer = [ scraps_record, scraps_record(@config.field(:playable_url) => "https://elsewhere.example.org/x", @config.field(:code_url) => "https://github.com/z/other").merge("id" => "recOTHER00000000") ]
    flags = Ships::Originality.call(@ship, info: { fork: false })

    assert_equal "flagged", flags[:status]
    assert_equal 1, flags[:flags].size
    assert_match(/possible double claim: Scraps v2 approved 5\.3 hours on 12\/14\/2026 for the same playable link/, flags[:flags].sole)
    assert_includes flags[:notes], "This player also had 1 record approved in other programs since this ship's window began (11/7/2026)"
  end
end
