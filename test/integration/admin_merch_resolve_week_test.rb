require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/weekless_claims_helper"

# The staff cleanup of merch claims an old pod left without a week (boss chain cutover): the section on /admin/merch and its one confirmed,
# audited action.
class AdminMerchResolveWeekTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include WeeklessClaimsHelper

  setup do
    Flipper.enable(:merch_track)
    @person = users(:new_user)
    @person.update_columns(display_name: "Pat Teen")
    @boss = legacy_boss
    as_admin(users(:onboarded))
  end

  def audit_rows = AdminAuditEvent.where(action: "merch_claim_week_resolved")

  test "the page lists claims without a week with the claim in the way, and says so when there are none" do
    get "/admin/merch"
    assert_select "#weekless-title", text: /Claims without a week/
    assert_select "#weekless", text: /None\. Every claim has a week/

    old = raw_claim(@person, boss_id: @boss, item: "Old sticker")
    holder = raw_claim(@person, week: WEEKLESS_WEEK, item: "New sticker")
    get "/admin/merch"
    assert_select "#weekless-count", text: "1"
    assert_select "#weekless-claim-#{old}" do
      assert_select "td", text: /Claim #{holder}.*New sticker, requested/m
      assert_select "button", text: "Resolve clash"
      assert_select "input[type=checkbox][name=confirm][required]"
    end
  end

  test "a claim with no clash takes its boss's week and one audit row records ids and a count only" do
    old = raw_claim(@person, boss_id: @boss)
    get "/admin/merch"
    assert_select "#weekless-claim-#{old} button", text: "Set week"

    patch "/admin/merch/#{old}/resolve_week", params: { confirm: "1" }

    assert_redirected_to "/admin/merch"
    assert_equal WEEKLESS_WEEK, claim_row(old)["week_starts_on"]
    event = audit_rows.sole
    assert_equal [ "MerchClaim", old ], [ event.subject_type, event.subject_id ]
    assert_equal({ "claim_id" => old, "removed_claim_id" => nil, "claims_removed" => 0 }, event.metadata)

    patch "/admin/merch/#{old}/resolve_week", params: { confirm: "1" }
    assert_equal 1, audit_rows.count, "a repeat changes nothing and writes nothing"
  end

  test "a clash keeps the claim furthest along, deletes the other and audits both ids" do
    old = raw_claim(@person, boss_id: @boss, status: "fulfilled", item: "Old")
    new = raw_claim(@person, week: WEEKLESS_WEEK, status: "requested", item: "New")

    patch "/admin/merch/#{old}/resolve_week", params: { confirm: "1" }

    assert_nil claim_row(new), "the less advanced claim is gone"
    assert_equal WEEKLESS_WEEK, claim_row(old)["week_starts_on"]
    assert_equal({ "claim_id" => old, "removed_claim_id" => new, "claims_removed" => 1 }, audit_rows.sole.metadata)
    follow_redirect!
    assert_select ".alert, .notice, [role=status]", text: /duplicate claim was removed/
  end

  test "nothing happens without the confirmation" do
    old = raw_claim(@person, boss_id: @boss)

    patch "/admin/merch/#{old}/resolve_week"

    assert_redirected_to "/admin/merch"
    assert_nil claim_row(old)["week_starts_on"]
    assert_empty audit_rows
  end

  test "a fulfilled claim is never deleted: the resolve is refused with the reason and nothing is written" do
    old = raw_claim(@person, boss_id: @boss, status: "fulfilled", claimed_at: Time.utc(2026, 11, 28))
    new = raw_claim(@person, week: WEEKLESS_WEEK, status: "fulfilled", claimed_at: Time.utc(2026, 11, 29))

    patch "/admin/merch/#{old}/resolve_week", params: { confirm: "1" }
    follow_redirect!

    assert_match(/never deleted/, response.body)
    assert_predicate claim_row(old), :present?
    assert_predicate claim_row(new), :present?
    assert_nil claim_row(old)["week_starts_on"]
    assert_empty audit_rows
  end

  test "a claim that is gone is a polite no-op, and only an admin may resolve" do
    patch "/admin/merch/0/resolve_week", params: { confirm: "1" }
    assert_redirected_to "/admin/merch"
    assert_empty audit_rows

    old = raw_claim(@person, boss_id: @boss)
    ENV["ADMIN_HCA_UIDS"] = ""
    patch "/admin/merch/#{old}/resolve_week", params: { confirm: "1" }
    assert_response :not_found
    assert_nil claim_row(old)["week_starts_on"]
    assert_empty audit_rows
  end

  test "with the flag off the route is a 404" do
    Flipper.disable(:merch_track)
    old = raw_claim(@person, boss_id: @boss)
    patch "/admin/merch/#{old}/resolve_week", params: { confirm: "1" }
    assert_response :not_found
    assert_nil claim_row(old)["week_starts_on"]
  end

  test "a claim whose boss did not start on a Friday offers no button, and forcing the request is a refusal, not a server error" do
    old = raw_claim(@person, boss_id: legacy_boss(starts_on: WEEKLESS_WEEK + 2, ended: true))
    get "/admin/merch"
    assert_select "#weekless-claim-#{old}", text: /Friday start/
    assert_select "#weekless-claim-#{old} button", count: 0

    patch "/admin/merch/#{old}/resolve_week", params: { confirm: "1" }
    follow_redirect!

    assert_match(/Friday start/, response.body)
    assert_nil claim_row(old)["week_starts_on"]
    assert_empty audit_rows
  end
end
