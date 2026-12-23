require "test_helper"
require_relative "../../support/coins_helper"

class Coins::ApproveShipTest < ActiveSupport::TestCase
  include CoinsHelper

  D = ->(day) { Date.new(2026, 11, day) }
  NOW = Time.utc(2026, 11, 20, 12)

  setup do
    @user = build_user(created_on: Date.new(2026, 11, 1))
    @source = StubHoursSource.new
    @ship = Struct.new(:id) { def self.name = "Ship" }.new(7)
  end

  def approve(approved_seconds:, dates:, ship: @ship, **extra)
    Coins::ApproveShip.call(user: @user, ship_reference: ship, approved_seconds: approved_seconds, window_dates: dates, source: @source, now: NOW, **extra)
  end

  def entries = CoinTransaction.where(user_id: @user.id).order(:id)

  test "writes one ship_approval and one streak_bonus entry from settled bonus_bps" do
    # Nov 1 to Nov 3: streak days 1, 2, 3 at 4%, 5%, 5.8% of an hour each.
    @source.seconds = { D[1] => 3600, D[2] => 3600, D[3] => 3600 }
    result = approve(approved_seconds: 3 * 3600, dates: D[1]..D[3])

    assert_equal 30, result.base_coins
    # 10 * (0.04 + 0.05 + 0.058) = 1.48 coins of bonus, rounded down: 31 in all
    assert_equal 1, result.bonus_coins
    assert_equal 31, result.total_coins
    assert_equal [ "ship_approval", "streak_bonus" ], entries.map(&:kind)
    assert_equal [ 30, 1 ], entries.map(&:amount)
    assert_equal [ "ship_approval:Ship:7", "streak_bonus:Ship:7" ], entries.map(&:idempotency_key)
    assert_equal [ [ "Ship", 7 ] ] * 2, entries.map { |e| [ e.reference_type, e.reference_id ] }
    assert_equal 31, Coins::Balance.total(@user)
    assert_not result.already_approved
    assert_empty result.unsettled_dates
  end

  test "approving the same ship twice credits once" do
    @source.seconds = { D[1] => 4 * 3600 }
    first = approve(approved_seconds: 4 * 3600, dates: [ D[1] ])
    second = approve(approved_seconds: 4 * 3600, dates: [ D[1] ])
    assert second.already_approved
    assert_equal 41, first.total_coins # 40 base, a 1.6 bonus rounded down
    assert_equal first.total_coins, second.total_coins
    assert_equal first.base_entry.id, second.base_entry.id
    assert_equal 2, entries.count
    assert_equal first.total_coins, Coins::Balance.total(@user)
  end

  test "approving twice with different numbers still credits once, with the first numbers" do
    @source.seconds = { D[1] => 7200 }
    approve(approved_seconds: 3600, dates: [ D[1] ])
    approve(approved_seconds: 7200, dates: [ D[1] ])
    assert_equal 10 + 0, entries.where(kind: "ship_approval").sum(:amount)
  end

  test "different ships are independent" do
    @source.seconds = { D[1] => 4 * 3600, D[2] => 4 * 3600 }
    approve(approved_seconds: 4 * 3600, dates: [ D[1] ])
    other = Struct.new(:id) { def self.name = "Ship" }.new(8)
    approve(approved_seconds: 4 * 3600, dates: [ D[2] ], ship: other)
    assert_equal 4, entries.count
  end

  test "a day with no streak bonus writes only the ship_approval entry" do
    @source.seconds = { D[1] => 600 } # under 15 minutes: no bonus
    result = approve(approved_seconds: 600, dates: [ D[1] ])
    assert_equal [ 2, 0 ], [ result.base_coins, result.bonus_coins ] # 1.67 coins round to 2
    assert_equal [ "ship_approval" ], entries.map(&:kind)
    assert_nil result.bonus_entry
  end

  test "a ship worth less than half a coin writes nothing" do
    @source.seconds = { D[1] => 100 } # 0.28 coin rounds to 0
    result = approve(approved_seconds: 100, dates: [ D[1] ])
    assert_equal 0, result.total_coins
    assert_equal 0, entries.count
  end

  test "the gradient applies after 5 hours since the previous ship" do
    @source.seconds = { D[1] => 5 * 3600, D[2] => 5 * 3600 }
    result = approve(approved_seconds: 10 * 3600, dates: D[1]..D[2])
    # 5h at 10 + the fall hour (9) + 4h at 8 = 91 base
    assert_equal 91, result.base_coins
    assert_equal [ 0, 5 * 3600 ], result.payout.per_date.values.map { |row| row[:counted_before_seconds] }
  end

  test "hours coded before the cutoff keep the full rate when the approval reads the config" do
    @source.seconds = { D[1] => 5 * 3600, D[2] => 5 * 3600 }
    cutoff = Game::Config.current.with(deflation_from: D[2].in_time_zone("UTC").to_time) # the 2nd is the first date after it
    result = approve(approved_seconds: 10 * 3600, dates: D[1]..D[2], config: cutoff)
    assert_equal [ false, true ], result.payout.per_date.values.map { |row| row[:deflates] }
    assert_equal 91, result.base_coins, "5 old hours (50), then the new hours from the 5h mark: the fall hour (9) and 4 at 8"
  end

  test "a project's first ship starts the fall at 10 hours" do
    @source.seconds = { D[1] => 5 * 3600, D[2] => 5 * 3600 }
    result = approve(approved_seconds: 10 * 3600, dates: D[1]..D[2], first_ship: true)
    assert_equal 100, result.base_coins
  end

  test "hours already counted before the window deflate sooner" do
    @source.seconds = { D[1] => 3600 }
    result = approve(approved_seconds: 3600, dates: [ D[1] ], hours_since_previous_ship_before_window: 6)
    assert_equal 8, result.base_coins
  end

  test "dates that are not settled yet earn no bonus and are reported" do
    @source.seconds = { D[19] => 3600, D[20] => 3600 }
    # NOW is Nov 20 12:00 UTC: Nov 19 is settled (settled at Nov 20 06:00), Nov 20 is not.
    result = approve(approved_seconds: 7200, dates: [ D[19], D[20] ])
    assert_equal [ D[20] ], result.unsettled_dates
    assert_equal 20, result.base_coins
    assert_equal 0, DailyResult.where(user_id: @user.id, local_date: D[20]).count
    assert_equal 1, DailyResult.where(user_id: @user.id, local_date: D[19]).count
  end

  test "approval settles the needed days first" do
    @source.seconds = quick_days(D[1]..D[5], seconds: 3600)
    assert_equal 0, DailyResult.where(user_id: @user.id).count
    approve(approved_seconds: 5 * 3600, dates: D[1]..D[5])
    assert_operator DailyResult.where(user_id: @user.id).count, :>=, 5
  end

  test "dates before the account existed earn no bonus and are not reported as unsettled" do
    @source.seconds = { Date.new(2026, 10, 25) => 3600 }
    result = approve(approved_seconds: 3600, dates: [ Date.new(2026, 10, 25) ])
    assert_equal [ 10, 0 ], [ result.base_coins, result.bonus_coins ]
    assert_empty result.unsettled_dates
  end

  test "approved time with no coded time in the window is refused and writes nothing" do
    assert_raises(Coins::ShipPayout::NothingToAllocate) { approve(approved_seconds: 3600, dates: [ D[1] ]) }
    assert_equal 0, entries.count
  end

  test "arguments are checked" do
    assert_raises(ArgumentError) { approve(approved_seconds: 100, dates: []) }
    assert_raises(ArgumentError) { approve(approved_seconds: 100, dates: [ D[1] ], ship: nil) }
  end

  test "a [type, id] pair works as the reference" do
    @source.seconds = { D[1] => 3600 }
    result = approve(approved_seconds: 3600, dates: [ D[1] ], ship: [ "Ship", 99 ])
    assert_equal "ship_approval:Ship:99", result.base_entry.idempotency_key
  end

  test "a late hours entry after settlement does not change the bonus, but is counted as coded time" do
    @source.seconds = { D[1] => 900 }
    Game::Settle.call(@user, through: NOW, source: @source)
    @source.seconds = { D[1] => 3600 }
    result = approve(approved_seconds: 3600, dates: [ D[1] ])
    # The settled day had 900 seconds (day 1, 4%): its bonus_bps still applies to the full coded hour.
    assert_equal 400, DailyResult.find_by(user_id: @user.id, local_date: D[1]).bonus_bps
    assert_equal [ 10, 0 ], [ result.base_coins, result.bonus_coins ] # a 0.4 bonus rounds down
  end

  test "a payout written before the rounding change is history: a replay returns the stored amounts and never recomputes" do
    # 2 hours on a day-4 streak (6.7%): a 1.34 bonus, which today rounds down to 1. An older rule paid 20 + 2 for the same ship
    # (day 4 was 9.2%, a bonus rounded half up), and that stays what it was.
    @source.seconds = quick_days(D[1]..D[3], seconds: 3600).merge(D[4] => 7200)
    Game::Settle.call(@user, through: NOW, source: @source)
    assert_equal 670, DailyResult.find_by(user_id: @user.id, local_date: D[4]).bonus_bps
    # What an approval made before deploy left in the ledger, written the way ApproveShip writes it.
    Coins::Ledger.credit(user: @user, amount: 20, kind: "ship_approval", idempotency_key: "ship_approval:Ship:7", reference: @ship, created_by: "ship_approval")
    Coins::Ledger.credit(user: @user, amount: 2, kind: "streak_bonus", idempotency_key: "streak_bonus:Ship:7", reference: @ship, created_by: "ship_approval")
    stored = entries.map { |row| [ row.id, row.amount ] }

    replay = approve(approved_seconds: 7200, dates: [ D[4] ])
    assert replay.already_approved
    assert_equal [ 20, 2, 22 ], [ replay.base_coins, replay.bonus_coins, replay.total_coins ], "the stored amounts, not today's 20 + 1"
    assert_nil replay.payout, "nothing is recomputed on a replay"
    assert_equal stored, entries.map { |row| [ row.id, row.amount ] }, "no row written or changed"
    assert_equal 22, Coins::Balance.total(@user)

    # The same ship approved fresh today (another reference) is paid by the new rule.
    fresh = approve(approved_seconds: 7200, dates: [ D[4] ], ship: [ "Ship", 70 ])
    assert_equal [ 20, 1, 21 ], [ fresh.base_coins, fresh.bonus_coins, fresh.total_coins ]
  end

  test "property: the ledger rows of each approval are whole and sum to the payout total" do
    random = Random.new(1203)
    @source.seconds = (1..18).to_h { |day| [ D[day], random.rand(0..9000) ] }
    Game::Settle.call(@user, through: NOW, source: @source)
    40.times do |i|
      start = random.rand(1..15)
      dates = (D[start]..D[start + random.rand(0..3)]).to_a
      coded = @source.seconds.slice(*dates).values.sum
      next if coded.zero?

      result = approve(approved_seconds: random.rand(1..coded), dates: dates, ship: [ "Ship", 1000 + i ])
      rows = CoinTransaction.where(user_id: @user.id, reference_type: "Ship", reference_id: 1000 + i)
      assert rows.all? { |row| row.amount.is_a?(Integer) && row.amount.positive? }
      assert_equal result.total_coins, rows.sum(:amount), "ship #{i}"
      assert_equal result.payout.total_coins, result.base_coins + result.bonus_coins
      assert_operator result.bonus_coins, :>=, 0
    end
    assert_equal CoinTransaction.where(user_id: @user.id).sum(:amount), Coins::Balance.total(@user)
  end
end
