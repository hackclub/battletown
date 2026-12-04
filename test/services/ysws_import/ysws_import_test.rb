require "test_helper"
require_relative "../../support/ysws_import_helper"

class YswsImportTest < ActiveSupport::TestCase
  include YswsImportHelper

  setup do
    @new = users(:new_user)  # new@example.com, not onboarded
    @old = users(:onboarded) # done@example.com, finished onboarding
  end

  test "matching stores ships for a new person and reports a choice" do
    crescent_ships_for("new@example.com", crescent_ship("rec1"))
    assert YswsImport::Matcher.call(@new, source: YswsImport::Fake.new)
    assert_equal :projects, YswsImport::Choice.for(@new).step
    assert_equal 1, @new.projects.count
  end

  test "no match, or the source down, means the normal onboarding" do
    assert_not YswsImport::Matcher.call(@new, source: YswsImport::Fake.new)
    YswsImport::Fake.error = true
    assert_not YswsImport::Matcher.call(@new, source: YswsImport::Fake.new)
    assert_nil YswsImport::Choice.for(@new)
  end

  test "the matching is by email, case-insensitively" do
    crescent_ships_for("new@example.com", crescent_ship("rec1"))
    @new.update_columns(email: "New@Example.com")
    assert YswsImport::Matcher.call(@new.reload, source: YswsImport::Fake.new)
  end

  test "the bonus is paid once through the ledger, and only for a picked project" do
    crescent_ships_for("new@example.com", crescent_ship("rec1"))
    YswsImport::Matcher.call(@new, source: YswsImport::Fake.new)
    assert_nil YswsImport::Bonus.credit!(@new, crescent)
    @new.imported_ships.sole.pick!
    2.times { YswsImport::Bonus.credit!(@new, crescent) }
    assert_equal 1, CoinTransaction.where(user: @new, kind: "ysws_import").count
    assert_equal 5, CoinTransaction.find_by!(user: @new, kind: "ysws_import").amount
  end

  test "a start-new choice offers nothing again and pays nothing" do
    crescent_ships_for("new@example.com", crescent_ship("rec1"))
    YswsImport::Matcher.call(@new, source: YswsImport::Fake.new)
    ImportedShip.decline_all!(@new, "crescent")
    assert_nil YswsImport::Choice.for(@new)
    assert_nil YswsImport::Bonus.credit!(@new, crescent)
  end

  test "a player who already finished onboarding is looked up once and offered the import, with no project made yet" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"), crescent_ship("rec2", title: "Two"))
    assert_not YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    assert_not_nil @old.reload.ysws_import_checked_at
    assert_equal 2, @old.imported_ships.count
    assert_equal 0, @old.projects.count
    assert_equal crescent.key, YswsImport::Offer.for(@old)&.key
  end

  test "an onboarded player is checked once, and a failed lookup is retried next time" do
    YswsImport::Fake.error = true
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    assert_nil @old.reload.ysws_import_checked_at
    YswsImport::Fake.error = nil
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    assert_not_nil @old.reload.ysws_import_checked_at
    crescent_ships_for("done@example.com", crescent_ship("rec1"))
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new) # already checked: the source is not asked again
    assert_equal 0, @old.imported_ships.count
    assert_nil YswsImport::Offer.for(@old)
  end

  test "importing from the offer makes inactive projects, keeps their active one, and pays once" do
    mine = Project.create!(user: @old, name: "Mine")
    mine.make_active!
    crescent_ships_for("done@example.com", crescent_ship("rec1", title: "One"), crescent_ship("rec2", title: "Two"))
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)

    assert_equal 2, YswsImport::Offer.import!(@old, crescent)
    assert_equal [ "Mine" ], @old.projects.where(active: true).map(&:name)
    assert_equal 3, @old.projects.count
    assert_equal 1, CoinTransaction.where(user: @old, kind: "ysws_import").count
    assert_nil YswsImport::Offer.for(@old)
    YswsImport::Offer.import!(@old, crescent) # a second press changes nothing
    assert_equal 3, @old.projects.count
    assert_equal 1, CoinTransaction.where(user: @old, kind: "ysws_import").count
  end

  test "the offer's bonus uses the onboarding path's key, so it can never pay twice" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"))
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    Coins::Ledger.credit(user: @old, amount: 5, kind: "ysws_import", idempotency_key: crescent.bonus_key(@old), note: "earlier")
    assert_nil YswsImport::Offer.for(@old) # already paid: no card
    YswsImport::Offer.import!(@old, crescent)
    assert_equal 1, CoinTransaction.where(user: @old, kind: "ysws_import").count
  end

  test "dismissing hides the offer for good and pays nothing" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"))
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    YswsImport::Offer.dismiss!(@old, crescent)
    assert_nil YswsImport::Offer.for(@old)
    assert_equal 0, CoinTransaction.where(user: @old, kind: "ysws_import").count
  end
end
