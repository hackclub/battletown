require "test_helper"
require_relative "../../support/merch_helper"
require_relative "../../support/weekless_claims_helper"

class MerchTrack::ResolveWeeklessTest < ActiveSupport::TestCase
  include MerchHelper
  include WeeklessClaimsHelper

  setup do
    Flipper.enable(:merch_track)
    @admin = users(:onboarded)
    @admin.update_columns(hca_uid: "ident!resolve-admin")
    @original_env = ENV["ADMIN_HCA_UIDS"]
    ENV["ADMIN_HCA_UIDS"] = "ident!resolve-admin"
    @user = users(:new_user)
    @boss = legacy_boss
  end

  teardown { @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env }

  def resolve(claim_id, by: @admin) = MerchTrack::ResolveWeekless.call(claim_id: claim_id, by: by)

  def exists?(id) = claim_row(id).present?

  test "without a clash the claim takes its boss's first day, and a repeat changes nothing" do
    old = raw_claim(@user, boss_id: @boss)

    result = resolve(old)

    assert_equal [ :week_set, old, nil ], [ result.outcome, result.kept_id, result.removed_id ]
    assert_equal WEEKLESS_WEEK, claim_row(old)["week_starts_on"]
    assert_equal @boss, claim_row(old)["boss_id"], "the boss column is left for the contract release"
    assert_equal :unchanged, resolve(old).outcome
  end

  test "with a clash the claim that is further along stays: fulfilled over requested over cancelled" do
    { %w[requested fulfilled] => :partner, %w[fulfilled requested] => :old, %w[cancelled requested] => :partner, %w[requested cancelled] => :old }.each do |(old_status, new_status), kept|
      user = build_user
      old = raw_claim(user, boss_id: @boss, status: old_status, item: "Old")
      new = raw_claim(user, week: WEEKLESS_WEEK, status: new_status, item: "New")
      result = resolve(old)
      assert_equal :duplicate_removed, result.outcome
      survivor, gone = kept == :old ? [ old, new ] : [ new, old ]
      assert_equal [ survivor, gone ], [ result.kept_id, result.removed_id ], "#{old_status} (old) against #{new_status} (new)"
      assert exists?(survivor)
      assert_not exists?(gone)
      assert_equal WEEKLESS_WEEK, claim_row(survivor)["week_starts_on"]
    end
  end

  test "a tie keeps the newer claim, by claim time and then by id" do
    user = build_user
    older_old = raw_claim(user, boss_id: @boss, claimed_at: Time.utc(2026, 11, 28))
    newer_new = raw_claim(user, week: WEEKLESS_WEEK, claimed_at: Time.utc(2026, 11, 29))
    assert_equal newer_new, resolve(older_old).kept_id

    other = build_user
    newer_old = raw_claim(other, boss_id: @boss, claimed_at: Time.utc(2026, 11, 30))
    older_new = raw_claim(other, week: WEEKLESS_WEEK, claimed_at: Time.utc(2026, 11, 28))
    assert_equal newer_old, resolve(newer_old).kept_id
    assert_not exists?(older_new)
    assert_equal WEEKLESS_WEEK, claim_row(newer_old)["week_starts_on"], "the old claim took the week once the other was gone"
  end

  test "a fulfilled claim is never deleted: two fulfilled claims are refused and both stay" do
    old = raw_claim(@user, boss_id: @boss, status: "fulfilled", item: "Old", claimed_at: Time.utc(2026, 11, 28))
    new = raw_claim(@user, week: WEEKLESS_WEEK, status: "fulfilled", item: "New", claimed_at: Time.utc(2026, 11, 29))

    error = assert_raises(MerchTrack::ResolveWeekless::Refused) { resolve(old) }

    assert_match(/never deleted/, error.message)
    assert_predicate claim_row(old), :present?
    assert_predicate claim_row(new), :present?
    assert_nil claim_row(old)["week_starts_on"], "nothing was changed"
  end

  test "a claim with no boss cannot be resolved by the tool, and a non-admin cannot resolve anything" do
    orphan = raw_claim(@user)
    assert_raises(MerchTrack::ResolveWeekless::Refused) { resolve(orphan) }

    old = raw_claim(build_user, boss_id: @boss)
    assert_raises(MerchTrack::ResolveWeekless::Refused) { resolve(old, by: users(:new_user)) }
    assert_nil claim_row(old)["week_starts_on"]
    assert_equal :unchanged, resolve(0).outcome, "a claim that is gone is not an error"
  end

  test "it is off with the flag" do
    old = raw_claim(@user, boss_id: @boss)
    without_feature(:merch_track) { assert_raises(MerchTrack::Unavailable) { resolve(old) } }
  end

  test "pending lists the claims without a week with the week they would take and the claim in the way" do
    clash = raw_claim(@user, boss_id: @boss)
    holder = raw_claim(@user, week: WEEKLESS_WEEK)
    free = raw_claim(build_user, boss_id: legacy_boss(starts_on: WEEKLESS_WEEK + 7, ended: true))
    orphan = raw_claim(build_user)

    rows = MerchTrack::ResolveWeekless.pending.index_by { |row| row.claim.id }

    assert_equal [ clash, free, orphan ].sort, rows.keys.sort
    assert_equal [ WEEKLESS_WEEK, holder ], [ rows[clash].week, rows[clash].partner.id ]
    assert_equal [ WEEKLESS_WEEK + 7, nil ], [ rows[free].week, rows[free].partner ]
    assert_equal [ nil, nil ], [ rows[orphan].week, rows[orphan].partner ]
    assert_equal 3, MerchTrack::ResolveWeekless.count
  end

  test "a boss that does not start on a Friday gives no week: the list says so and the resolve is refused before the database check can raise" do
    saturday = legacy_boss(starts_on: WEEKLESS_WEEK + 1, ended: true)
    old = raw_claim(@user, boss_id: saturday)

    row = MerchTrack::ResolveWeekless.pending.sole
    assert_equal [ old, nil, nil ], [ row.claim.id, row.week, row.partner ]
    assert_raises(MerchTrack::ResolveWeekless::Refused) { resolve(old) }
    assert_nil claim_row(old)["week_starts_on"]
  end

  test "pending finds every claim in the way with a fixed number of queries, however many claims are listed" do
    queries = lambda do
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { MerchTrack::ResolveWeekless.pending }
      count
    end
    raw_claim(@user, boss_id: @boss)
    raw_claim(@user, week: WEEKLESS_WEEK)
    few = queries.call
    4.times do
      user = build_user
      raw_claim(user, boss_id: @boss)
      raw_claim(user, week: WEEKLESS_WEEK)
    end

    assert_equal few, queries.call
    assert_equal 5, MerchTrack::ResolveWeekless.pending.count { |row| row.partner }
  end
end
