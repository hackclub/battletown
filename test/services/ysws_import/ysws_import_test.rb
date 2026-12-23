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

  test "a failed lookup for an onboarded player is retried next time, and the flag only records that a lookup happened" do
    YswsImport::Fake.error = true
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    assert_nil @old.reload.ysws_import_checked_at
    YswsImport::Fake.error = nil
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    assert_not_nil @old.reload.ysws_import_checked_at
    assert_nil YswsImport::Offer.for(@old)
  end

  test "an onboarded player already flagged as checked is still looked up for a program with no ships stored (Terra)" do
    @old.update_columns(ysws_import_checked_at: 1.day.ago)
    terra_ships_for("done@example.com", terra_ship("recT1"))
    assert_not YswsImport::Matcher.call(@old.reload, source: YswsImport::Fake.new)
    assert_equal [ "terra" ], @old.imported_ships.pluck(:ysws)
    assert_equal 0, @old.projects.count
    assert_equal "terra", YswsImport::Offer.for(@old)&.key
  end

  test "a flagged player with a Crescent import stored still gets Terra, and Crescent is not offered or stored twice" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"))
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new) # the earlier lookup: Crescent stored, the flag set
    YswsImport::Offer.import!(@old, crescent) # they took the Crescent offer
    assert_not_nil @old.reload.ysws_import_checked_at
    crescent_ships_for("done@example.com", crescent_ship("rec1"), crescent_ship("rec9", title: "Newer Crescent ship"))
    terra_ships_for("done@example.com", terra_ship("recT1"))
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    assert_equal 1, @old.imported_ships.for_program("crescent").count # a program already held is not looked up again
    assert_equal 1, @old.imported_ships.for_program("terra").count
    assert_equal "terra", YswsImport::Offer.for(@old)&.key
    assert_not YswsImport::Offer.offered?(@old, crescent)
  end

  test "a flagged player whose Crescent offer is still open sees Crescent first, then Terra after it" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"))
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    terra_ships_for("done@example.com", terra_ship("recT1"))
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    assert_equal "crescent", YswsImport::Offer.for(@old).key
    YswsImport::Offer.dismiss!(@old, crescent)
    assert_equal "terra", YswsImport::Offer.for(@old).key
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

  test "Terra is a program with its own name and bonus" do
    assert_equal [ "crescent", "terra" ], YswsImport::PROGRAMS
    assert_equal [ "Terra", 0, "ysws_import:terra:#{@new.id}", "Terra project" ], [ terra.ysws_name, terra.bonus_coins, terra.bonus_key(@new), terra.fallback_title ]
    assert_equal "terra:sync", terra.sync_job
  end

  test "Terra matching is by email, case-insensitively, and only finds Terra ships" do
    terra_ships_for("new@example.com", terra_ship("recT1"))
    crescent_ships_for("other@example.com", crescent_ship("rec1"))
    @new.update_columns(email: "New@Example.com")
    assert YswsImport::Matcher.call(@new.reload, source: YswsImport::Fake.new)
    standing = YswsImport::Choice.for(@new)
    assert_equal [ "terra", :projects ], [ standing.program.key, standing.step ]
    assert_equal [ "terra" ], @new.imported_ships.pluck(:ysws)
    assert_equal 1, @new.projects.count
  end

  test "no Terra match, or the source down, means the normal onboarding" do
    crescent_ships_for("someone@example.com", crescent_ship("rec1"))
    assert_not YswsImport::Matcher.call(@new, source: YswsImport::Fake.new)
    assert_nil YswsImport::Choice.for(@new)
  end

  test "Terra pays no import bonus (the milestone replaces it) while Crescent's is still paid once, only for a picked project" do
    terra_ships_for("new@example.com", terra_ship("recT1"))
    crescent_ships_for("new@example.com", crescent_ship("rec1"))
    YswsImport::Matcher.call(@new, source: YswsImport::Fake.new)
    @new.imported_ships.for_program("terra").sole.pick!
    2.times { assert_nil YswsImport::Bonus.credit!(@new, terra) }
    assert_nil YswsImport::Bonus.credit!(@new, crescent) # nothing picked from Crescent
    @new.imported_ships.for_program("crescent").sole.pick!
    2.times { YswsImport::Bonus.credit!(@new, crescent) }
    assert_equal [ 5 ], CoinTransaction.where(user: @new, kind: "ysws_import").pluck(:amount)
    assert YswsImport::Bonus.credited?(@new, crescent)
    assert_not YswsImport::Bonus.credited?(@new, terra)
  end

  test "an onboarded player's Terra ships are offered, not made into projects, and importing pays no coins" do
    terra_ships_for("done@example.com", terra_ship("recT1"), terra_ship("recT2", title: "Two"))
    assert_not YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    assert_equal 0, @old.projects.count
    assert_equal "terra", YswsImport::Offer.for(@old)&.key
    assert_equal 2, YswsImport::Offer.import!(@old, terra)
    assert_equal 0, CoinTransaction.where(user: @old, kind: "ysws_import").count
    assert_nil YswsImport::Offer.for(@old)
  end

  test "the fake source finds Terra ships in development for terra addresses only" do
    original = Rails.env
    Rails.env = "development"
    begin
      fake = YswsImport::Fake.new
      assert_equal 3, fake.ships_for("terra@example.com", program: terra).size
      assert_equal 1, fake.ships_for("terra-one@example.com", program: terra).size
      assert_equal 0, fake.ships_for("terra-none@example.com", program: terra).size
      assert_equal 0, fake.ships_for("terra@example.com", program: crescent).size
      assert_equal 0, fake.ships_for("mira@example.com", program: terra).size
      assert_equal 3, fake.ships_for("mira@example.com", program: crescent).size
    ensure
      Rails.env = original
    end
  end

  test "dismissing hides the offer for good and pays nothing" do
    crescent_ships_for("done@example.com", crescent_ship("rec1"))
    YswsImport::Matcher.call(@old, source: YswsImport::Fake.new)
    YswsImport::Offer.dismiss!(@old, crescent)
    assert_nil YswsImport::Offer.for(@old)
    assert_equal 0, CoinTransaction.where(user: @old, kind: "ysws_import").count
  end
end
