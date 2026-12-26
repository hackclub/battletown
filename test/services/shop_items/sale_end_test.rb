require "test_helper"
require_relative "../../support/ships_test_support"

# When the sale stops showing (the owner, 2026-12-24): 2 days after every ship sent in by December 31 is reviewed, unless a fixed end is set.
class ShopItems::SaleEndTest < ActiveSupport::TestCase
  include ShipsTestSupport

  DEADLINE = Time.iso8601("2026-12-31T23:59:59-05:00")
  JANUARY = Time.utc(2027, 1, 20)

  setup { ShopItems::Sale.reset! }
  teardown do
    travel_back
    ShopItems::Sale.reset!
  end

  def ship(status, submitted_at:, reviewed_at: nil, user: users(:onboarded))
    project = Project.create!(user: user, name: "Sale #{SecureRandom.hex(3)}", kind: "game", active: false)
    extra = { status: status, submitted_at: submitted_at, reviewed_at: reviewed_at }
    extra[:approved_seconds] = 3600 if status == "approved"
    extra[:rejection_reason] = "Fix the link." if status.in?(%w[rejected changes_needed])
    insert_ship_sql!(raw_ship_values(user, project, **extra))
    ShopItems::Sale.reset!
  end

  # Queries that read ships while the block runs.
  def ship_queries
    count = 0
    listener = ->(*, payload) { count += 1 if payload[:sql].match?(/\b"?ships"?\b/) && payload[:name] != "SCHEMA" }
    ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { yield }
    count
  end

  test "the settings: ships by 23:59 Eastern on December 31, 2 days of grace, no fixed end" do
    assert_equal DEADLINE, ShopItems::Sale.ships_by
    assert_equal 2, ShopItems::Sale.grace_days
    assert_nil ShopItems::Sale.settings[:ends_at]
  end

  test "up to December 31 the end is not known and no ship is read" do
    ship "approved", submitted_at: "2026-12-01 12:00:00", reviewed_at: "2026-12-02 12:00:00"
    travel_to DEADLINE - 1.minute
    assert_equal 0, ship_queries { assert_nil ShopItems::Sale.ends_at }
    assert ShopItems::Sale.live?
  end

  test "one waiting ship holds it open" do
    ship "approved", submitted_at: "2026-12-01 12:00:00", reviewed_at: "2026-12-02 12:00:00"
    ship "submitted", submitted_at: "2026-12-30 12:00:00"
    travel_to JANUARY
    assert_nil ShopItems::Sale.ends_at
    assert ShopItems::Sale.live?
  end

  test "it ends 2 days after the last review, sent back for changes included" do
    ship "approved", submitted_at: "2026-12-20 12:00:00", reviewed_at: "2027-01-03 12:00:00"
    ship "changes_needed", submitted_at: "2026-12-30 12:00:00", reviewed_at: "2027-01-08 12:00:00"
    finish = Time.utc(2027, 1, 10, 12)
    travel_to finish - 1.minute
    assert_equal finish, ShopItems::Sale.ends_at
    assert ShopItems::Sale.live?
    travel_to finish + 1.minute
    assert_not ShopItems::Sale.live?
  end

  test "with no ships it ends 2 days after December 31" do
    travel_to JANUARY
    assert_equal DEADLINE + 2.days, ShopItems::Sale.ends_at
    assert_not ShopItems::Sale.live?
  end

  test "a late January ship, a draft, a withdrawn ship and a staff or simulated ship do not hold it" do
    ship "submitted", submitted_at: "2027-01-05 12:00:00"
    ship "draft", submitted_at: nil
    ship "withdrawn", submitted_at: "2026-12-30 12:00:00"
    users(:onboarded).update_columns(analytics_excluded: true)
    ship "submitted", submitted_at: "2026-12-30 12:00:00"
    travel_to JANUARY
    assert_equal DEADLINE + 2.days, ShopItems::Sale.ends_at
    users(:onboarded).update_columns(analytics_excluded: false, hca_uid: "sim!sale")
    ShopItems::Sale.reset!
    assert_equal DEADLINE + 2.days, ShopItems::Sale.ends_at
  end

  test "a fixed end wins over the reviews" do
    ship "submitted", submitted_at: "2026-12-30 12:00:00"
    with_sale_ending(Time.utc(2027, 1, 5)) do
      travel_to Time.utc(2027, 1, 5, 0, 1)
      assert_equal 0, ship_queries { assert_not ShopItems::Sale.live? }
    end
  end

  test "asking once per prize reads the ships once, waiting or not" do
    ship "submitted", submitted_at: "2026-12-30 12:00:00"
    travel_to JANUARY
    assert_equal 1, ship_queries { 20.times { ShopItems::Sale.live? } }
  end

  test "the answer is kept between requests for a few minutes, the not-yet one too" do
    store = ActiveSupport::Cache::MemoryStore.new
    stub_method(Rails, :cache, -> { store }) do
      ship "submitted", submitted_at: "2026-12-30 12:00:00"
      travel_to JANUARY
      assert_nil ShopItems::Sale.ends_at
      ShopItems::Sale::Memo.reset # the next request
      assert_equal 0, ship_queries { assert_nil ShopItems::Sale.ends_at }
      travel 6.minutes
      ShopItems::Sale::Memo.reset
      assert_operator ship_queries { ShopItems::Sale.ends_at }, :>, 0
    end
  end
end
