require "test_helper"
require_relative "../support/merch_helper"

class MerchClaimTest < ActiveSupport::TestCase
  include MerchHelper

  setup { @user = build_user }

  def build_claim(**attrs)
    MerchClaim.new({ user: @user, week_starts_on: WEEK_START, item_key: "week_1_sticker", item_name: "Week 1 sticker", claimed_at: Time.current }.merge(attrs))
  end

  test "a claim needs an item, a known status, a claim time and a week" do
    assert build_claim.valid?
    assert_not build_claim(item_key: "").valid?
    assert_not build_claim(item_name: "").valid?
    assert_not build_claim(status: "lost").valid?
    assert_not build_claim(claimed_at: nil).valid?
    assert_not build_claim(week_starts_on: nil).valid?
  end

  test "the week must be the Friday that starts a week of the event" do
    assert build_claim(week_starts_on: WEEK_START + 7).valid?
    assert_not build_claim(week_starts_on: WEEK_START + 1).valid?, "a Saturday"
    assert_not build_claim(week_starts_on: WEEK_START - 7).valid?, "a Friday before the event"
    assert_includes build_claim(week_starts_on: WEEK_START + 3).tap(&:valid?).errors[:week_starts_on].to_sentence, "first day (a Friday)"
    assert_equal 1, build_claim.week.number
    assert_nil build_claim(week_starts_on: WEEK_START + 1).week
  end

  test "one claim per person per week, in the model and the database" do
    build_claim.save!
    assert_not build_claim.valid?
    assert_includes build_claim.tap(&:valid?).errors[:week_starts_on], "has already been taken"
    assert_raises(ActiveRecord::RecordNotUnique) { MerchClaim.transaction(requires_new: true) { build_claim.save!(validate: false) } }
    assert build_claim(week_starts_on: WEEK_START + 7).valid?, "another week is fine"
    assert build_claim(user: build_user).valid?, "another person is fine"
  end

  test "no boss is needed: a claim is about a week, and the old boss column is ignored" do
    assert_not_includes MerchClaim.column_names, "boss_id"
    claim = build_claim.tap(&:save!)
    assert_nil MerchClaim.connection.select_value("SELECT boss_id FROM merch_claims WHERE id = #{claim.id}")
    assert_equal WEEK_START, claim.reload.week_starts_on
  end

  test "the database refuses a week that is not a Friday" do
    assert_raises(ActiveRecord::StatementInvalid) { MerchClaim.transaction(requires_new: true) { build_claim(week_starts_on: WEEK_START + 1).save!(validate: false) } }
  end

  test "a claim holds no address, no coins and no free text" do
    assert_empty MerchClaim.column_names & %w[address street city phone coins amount note email name]
  end

  test "the foreign key cascades: deleting the person removes the claim" do
    build_claim.save!
    @user.delete
    assert_equal 0, MerchClaim.count
  end

  test "the data-deletion dry run counts and removes merch claims" do
    build_claim.save!
    subject = Privacy::TokenVerifier::Subject.new(emails: [], slack_id: nil, identity_id: @user.hca_uid)
    result = Privacy::Deleter.new(subject).call(dry_run: true)
    assert_equal 1, result.deleted["merch_claims"]
    assert_equal 1, MerchClaim.count, "a dry run rolls back"
    Privacy::Deleter.new(subject).call(dry_run: false)
    assert_equal 0, MerchClaim.count
  end
end
