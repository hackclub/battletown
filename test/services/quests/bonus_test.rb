require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/quests_helper"

# The quest bonus: easy +5%, medium +10%, hard +15% per reviewer-confirmed quest on the first 5 approved hours of a ship, one quest of each difficulty (so +30% at
# most), additive with the streak and team bonuses, rounded down as one running total, once per quest per player, nothing for a rejected ship.
class Quests::BonusTest < ActiveSupport::TestCase
  include CoinsHelper
  include ShipsTestSupport
  include QuestsHelper

  D = ->(day) { Date.new(2026, 11, day) }

  setup do
    Flipper.enable(:quests)
    travel_to(NOW)
    @user = quest_user
    @reviewer = users(:onboarded)
    @project = make_project(@user)
  end

  teardown { travel_back }

  # A submitted ship with `hours` coded on 10 Nov and `quests` attached (a number of fresh live quests, or the quests given).
  def ship_with(hours:, quests: 1, project: @project, date: D[10])
    code(@user, date, (hours * 3600).to_i)
    ship = submit_ship(project)
    list = quests.is_a?(Integer) ? Array.new(quests) { make_quest } : quests
    list.each { |quest| ShipQuest.create!(ship: ship, quest: quest, user: @user) }
    [ ship, list ]
  end

  # A row written before the one-per-difficulty rule (the model refuses it now), for ships that already carry two of one tier.
  def legacy_attach(ship, quest)
    ShipQuest.new(ship: ship, quest: quest, user: @user).tap { |row| row.save!(validate: false) }
  end

  def tiers(*names) = names.map { |tier| make_quest(difficulty: tier) }

  def approve(ship, ticked, hours: nil)
    Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: Ships::Approve.seconds_from_hours(ship, hours), reduction_reason: "Fewer hours", confirmed_quest_ids: ticked.map(&:id), now: NOW)
  end

  def quest_rows = CoinTransaction.where(user_id: @user.id, kind: "quest_reward").order(:id)

  test "one confirmed medium quest on a 5 hour ship adds 10% of its base: 5 coins at 10 coins an hour" do
    ship, quests = ship_with(hours: 5)
    result = approve(ship, quests)

    assert_equal 5, result.quests.coins
    assert_equal [ 5 ], quest_rows.pluck(:amount)
    assert_equal "quest:#{quests.first.id}:ship:#{ship.id}", quest_rows.first.idempotency_key
    assert_equal 50, ship.reload.coin_breakdown[:base]
    assert ShipQuest.find_by!(ship: ship, quest: quests.first).confirmed?
  end

  test "each tier pays its own percent of the first 5 hours: easy 5%, medium 10%, hard 15%, rounded down" do
    { "easy" => 2, "medium" => 5, "hard" => 7 }.each do |tier, coins|
      assert_equal coins, Quests::Bonus.coins_per_quest(5 * 3600, tier), tier
    end
    quests = tiers("easy", "medium", "hard")
    ship, = ship_with(hours: 5, quests: quests)
    result = approve(ship, quests)

    assert_equal [ 7, 5, 3 ], quest_rows.pluck(:amount), "biggest tier first: 7.5 pays 7 and carries the half to medium (5.5, pays 5), whose half makes easy 3"
    assert_equal 15, result.quests.coins, "together exactly +30% of the 50 base coins, never more"
  end

  test "mixed tiers add up: an easy and a hard quest on one ship are +20% of the base" do
    quests = tiers("easy", "hard")
    ship, = ship_with(hours: 4, quests: quests)
    approve(ship, quests)

    assert_equal 40, ship.reload.coin_breakdown[:base]
    assert_equal [ 6, 2 ], quest_rows.pluck(:amount), "15% and 5% of 40, hard first"
    assert_equal 8, quest_rows.sum(:amount)
  end

  test "a ship can not carry two quests of one difficulty" do
    first, second = tiers("hard", "hard")
    ship, = ship_with(hours: 5, quests: [ first ])

    error = assert_raises(ActiveRecord::RecordInvalid) { ShipQuest.create!(ship: ship, quest: second, user: @user) }
    assert_match "same difficulty", error.message
  end

  test "a ship that carried two of one tier before the rule is paid one per tier, the oldest row, and a 1 hour ship scales each tier" do
    quests = tiers("easy", "medium", "hard")
    ship, = ship_with(hours: 1, quests: quests)
    extra = legacy_attach(ship, make_quest(difficulty: "easy"))
    approve(ship, quests + [ extra.quest ])

    assert_equal [ 1, 1, 1 ], quest_rows.pluck(:amount), "15%, 10% and 5% of 10 coins as a running total: 1.5, 1.0 and 0.5 pay 1, 1 and 1"
    assert_equal 3, quest_rows.sum(:amount), "exactly +30% of the 10 base coins"
    assert_not extra.reload.confirmed?, "the second easy quest pays nothing"
  end

  test "three hard quests on a ship pay one hard quest: +15%, not +45%" do
    quests = tiers("hard", "hard", "hard")
    ship, = ship_with(hours: 5, quests: [ quests.first ])
    quests.drop(1).each { |quest| legacy_attach(ship, quest) }
    approve(ship, quests)

    assert_equal [ 7 ], quest_rows.pluck(:amount)
    assert_equal 1, ShipQuest.confirmed.where(ship: ship).count
    assert_equal quests.first.id, ShipQuest.confirmed.find_by!(ship: ship).quest_id, "the oldest row of the tier counts"
  end

  test "an unticked quest pays nothing" do
    quests = tiers("easy", "hard")
    ship, = ship_with(hours: 5, quests: quests)
    approve(ship, [ quests.last ])

    assert_equal [ 7 ], quest_rows.pluck(:amount)
    assert_not ShipQuest.find_by!(ship: ship, quest: quests.first).confirmed?
  end

  test "the bonus only covers the first 5 hours: a 10 hour ship earns the same quest coins as a 5 hour one" do
    quests = tiers("easy", "medium", "hard")
    ship, = ship_with(hours: 10, quests: quests)
    approve(ship, quests)

    assert_equal 100, ship.reload.coin_breakdown[:base], "a project's first ship: the full rate to 10 hours, so 10 hours are 100 coins"
    assert_equal 15, quest_rows.sum(:amount), "30% of the 50 coins the first 5 hours are worth"
  end

  test "the covered hours are never deflated: the per quest amount is the same however the deflation is tuned past the cap" do
    assert_equal 5, Quests::Bonus.coins_per_quest(5 * 3600, "medium")
    assert_equal 5, Quests::Bonus.coins_per_quest(12 * 3600, "medium")
    assert_equal 0, Quests::Bonus.coins_per_quest(0, "medium")
    assert_equal 5, Quests::Bonus.total_coins(9 * 3600, %w[medium medium medium]), "one per tier"
    assert_equal 15, Quests::Bonus.total_coins(5 * 3600, %w[easy medium hard easy hard]), "one of each tier, floored as one total: 7.5 + 5 + 2.5"

    # If the cap were raised past the deflation threshold the extra covered hours would be paid at the deflated rate like the base they are a percent of.
    wide = Quests::Config.from_hash(Rails.application.config_for(:game).fetch(:quests).merge(bonus_hours_cap: 8))
    assert_equal 7, Quests::Bonus.coins_per_quest(8 * 3600, "medium", config: wide), "6 h at 10 coins and 2 h at 8 is 76 coins; 10% of it is 7.6, rounded down"
  end

  test "it adds to the streak and team bonuses and never multiplies them: coins = base x (1 + streak + crew + quests)" do
    Flipper.enable(:team)
    mate = quest_user
    code(mate, D[10], 1800)
    team = Team.create!(invite_token: Team.new_token, invite_expires_at: 1.year.from_now)
    [ @user, mate ].each { |member| TeamMembership.create!(team: team, user: member, joined_at: Time.utc(2026, 11, 2)) }
    ship, quests = ship_with(hours: 5)
    Game::Config.current # settle happens in approval: day 1 of the streak is 5%
    approve(ship, quests)
    Teams::PayShip.call(ship.reload, now: NOW)

    rows = CoinTransaction.where(user_id: @user.id).group(:kind).sum(:amount)
    base = rows.fetch("ship_approval")
    assert_equal 50, base
    streak_bps = DailyResult.find_by!(user_id: @user.id, local_date: D[10]).bonus_bps
    assert_equal base * streak_bps / 10_000, rows.fetch("streak_bonus"), "the streak bonus is a percent of the base alone, rounded down"
    assert_equal base * 500 / 10_000, rows.fetch("team_bonus"), "the team bonus is a percent of the base alone, rounded down"
    assert_equal base * 1000 / 10_000, rows.fetch("quest_reward"), "the quest bonus is a percent of the base alone"
    exact = base * (1 + streak_bps / 10_000.0 + 0.05 + 0.10)
    assert_operator rows.values.sum, :<=, exact, "bonuses round down, so never past the exact amount"
    assert_in_delta exact, rows.values.sum, 3, "the three bonuses add; a product would be #{(base * (1 + streak_bps / 10_000.0) * 1.05 * 1.1).round(1)}"
  end

  test "a rejected ship pays nothing and its quests stay unconfirmed" do
    ship, quests = ship_with(hours: 5, quests: tiers("easy", "hard"))
    result = Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: Ships::Config.current.reject_reasons.first)

    assert result.rejected?
    assert_equal 0, CoinTransaction.where(user_id: @user.id).count
    assert_equal 0, ShipQuest.confirmed.where(ship: ship).count
    assert_equal quests.size, ShipQuest.where(ship: ship).count
  end

  test "approving again, or paying again, never pays a quest twice" do
    ship, quests = ship_with(hours: 5)
    approve(ship, quests)
    before = quest_rows.pluck(:id, :amount)

    assert approve(Ship.find(ship.id), quests).unavailable?, "a second approval finds the ship already approved"
    assert_equal 0, Quests::Bonus.call(ship: ship.reload, confirmed_quest_ids: quests.map(&:id), now: NOW).coins, "the row is already confirmed"
    assert_equal before, quest_rows.pluck(:id, :amount)
    # Even with the confirmation wiped, the ledger key returns the row already written instead of writing another.
    ShipQuest.where(ship: ship).update_all(confirmed_at: nil, coin_transaction_id: nil)
    assert_nothing_raised { Quests::Bonus.call(ship: ship.reload, confirmed_quest_ids: quests.map(&:id), now: NOW) }
    assert_equal before, quest_rows.pluck(:id, :amount)
  end

  test "a quest counts once per player: a later ship carrying it pays nothing" do
    first_ship, quests = ship_with(hours: 5)
    approve(first_ship, quests)
    assert_equal 5, quest_rows.sum(:amount)

    other = make_project(@user, name: "Second", hackatime: "second-project")
    code(@user, D[11], 5 * 3600, hackatime: "second-project")
    second = submit_ship(other)
    ShipQuest.create!(ship: second, quest: quests.first, user: @user)
    result = approve(second, quests)

    assert_equal 0, result.quests.coins
    assert_equal 5, quest_rows.sum(:amount)
    assert_equal 1, ShipQuest.confirmed.where(user_id: @user.id, quest_id: quests.first.id).count
  end

  test "the database allows one confirmed row per player and quest" do
    first_ship, quests = ship_with(hours: 5)
    approve(first_ship, quests)
    other = make_project(@user, name: "Second", hackatime: "second-project")
    code(@user, D[11], 3600, hackatime: "second-project")
    second = submit_ship(other)
    row = ShipQuest.create!(ship: second, quest: quests.first, user: @user)

    assert_raises(ActiveRecord::RecordNotUnique) { row.update!(confirmed_at: Time.current) }
  end

  test "nothing is paid while the quests flag is off" do
    ship, quests = ship_with(hours: 5)
    Flipper.disable(:quests)
    result = approve(ship, quests)

    assert_equal 0, result.quests.coins
    assert_equal 0, quest_rows.count
    assert_equal 0, Quests::Bonus.percent_for(@user)
  end

  test "percent_for is the percent the player would get on a ship right now, one per tier" do
    assert_equal 0, Quests::Bonus.percent_for(@user)
    ship, = ship_with(hours: 5, quests: tiers("easy", "hard"))
    assert_equal 20, Quests::Bonus.percent_for(@user)
    2.times { legacy_attach(ship, make_quest(difficulty: "hard")) }
    assert_equal 20, Quests::Bonus.percent_for(@user), "extra hard quests from before the rule add nothing"
    legacy_attach(ship, make_quest(difficulty: "medium"))
    assert_equal 30, Quests::Bonus.percent_for(@user), "one of each tier is the most"
  end
end
