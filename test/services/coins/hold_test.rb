require "test_helper"
require "rake"
require_relative "../../support/bosses_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/quests_helper"
require_relative "../../support/ships_test_support"

# Coins that wait for the boss (Coins::Hold, flag `coin_hold`): an approved ship's coins are held while its boss is alive and released, with the ledger
# row they would have had, when it ends. The ledger itself is never touched until then.
class Coins::HoldTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include BossesHelper
  include CoinsHelper
  include ShipsTestSupport
  include QuestsHelper

  D = ->(day) { Date.new(2026, 11, day) }
  APPROVED_AT = Time.utc(2026, 11, 10, 12)
  ENDED_AT = Time.utc(2026, 11, 20, 12)

  setup do
    Flipper.enable(:coin_hold)
    @user = build_user(created_on: D[1])
    @reviewer = users(:onboarded)
    @boss = make_boss(name: "Gary", spawned_at: Time.utc(2026, 11, 1), hp: 100_000, hp_per_hour_milli: 1000)
    @project = make_project(@user)
  end

  def three_hour_ship(project = @project, user = @user)
    (1..3).each { |day| code(user, D[day], HOUR, hackatime: project.hackatime_links.first.hackatime_project) }
    Ships::Submit.call(project: project, attributes: ship_attrs, submit: true, now: Time.utc(2026, 11, 4, 12))
  end

  def four_hour_days_ship(project, user, hackatime: "space-farm")
    (1..3).each { |day| code(user, D[day], 4 * HOUR, hackatime: hackatime) }
    Ships::Submit.call(project: project, attributes: ship_attrs, submit: true, now: Time.utc(2026, 11, 4, 12))
  end

  def approve(ship, quest_ids: [])
    Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, confirmed_quest_ids: quest_ids, now: APPROVED_AT)
  end

  def ledger(user = @user) = CoinTransaction.where(user_id: user.id).order(:id)

  def end_boss(boss = @boss, defeated: false)
    boss.update_columns(ended_at: ENDED_AT, defeated_at: (ENDED_AT if defeated))
    boss
  end

  # ---- flag off: exactly as today ----

  test "with the flag off an approval credits the ledger at once and writes no hold" do
    Flipper.disable(:coin_hold)
    ship = three_hour_ship
    result = approve(ship)

    assert_not result.credit.held
    assert_equal %w[ship_approval streak_bonus], ledger.map(&:kind)
    assert_equal 31, Coins::Balance.total(@user)
    assert_equal 0, CoinHold.count
  end

  # ---- flag on: holds ----

  test "approving a ship whose boss is alive holds its base and streak coins and leaves the ledger and balance alone" do
    ship = three_hour_ship
    assert_equal @boss.id, ship.boss_id
    result = approve(ship)

    assert result.credit.held
    assert_equal [ 30, 1 ], [ result.credit.base_coins, result.credit.bonus_coins ], "the amounts are worked out and frozen at approval as always"
    assert_empty ledger
    assert_equal 0, Coins::Balance.total(@user)
    holds = CoinHold.order(:id)
    assert_equal %w[ship_approval streak_bonus], holds.map(&:kind)
    assert_equal [ 30, 1 ], holds.map(&:amount)
    assert_equal [ ship.id ] * 2, holds.map(&:ship_id)
    assert_equal [ @boss.id ] * 2, holds.map(&:boss_id)
    assert_equal [ "ship_approval:Ship:#{ship.id}", "streak_bonus:Ship:#{ship.id}" ], holds.map(&:idempotency_key)
    assert_equal [ [ "Ship", ship.id ] ] * 2, holds.map { |hold| [ hold.reference_type, hold.reference_id ] }
    assert_equal({ base: 0, bonus: 0, quests: 0, total: 0 }, ship.reload.coin_breakdown, "nothing is in the ledger yet")
  end

  test "approving again (a double click) writes no second hold" do
    ship = three_hour_ship
    approve(ship)
    assert approve(Ship.find(ship.id)).unavailable?
    assert_equal 2, CoinHold.count
  end

  test "approving after the boss has ended credits at once" do
    ship = three_hour_ship
    end_boss
    result = approve(ship)

    assert_not result.credit.held
    assert_equal %w[ship_approval streak_bonus], ledger.map(&:kind)
    assert_equal 31, Coins::Balance.total(@user)
    assert_equal 0, CoinHold.count
  end

  test "a ship with no boss credits at once" do
    ship = three_hour_ship
    ship.update_columns(boss_id: nil)
    approve(ship)

    assert_equal 31, Coins::Balance.total(@user)
    assert_equal 0, CoinHold.count
  end

  test "the quest bonus is held too, the quest is used up, and its ledger row is linked on release" do
    Flipper.enable(:quests)
    travel_to(QuestsHelper::NOW) do
      quest_user = self.quest_user
      @user = quest_user
      project = make_project(@user)
      code(@user, D[10], 5 * HOUR, hackatime: "space-farm")
      ship = Ships::Submit.call(project: project, attributes: ship_attrs, submit: true)
      quest = make_quest(difficulty: "medium")
      row = ShipQuest.create!(ship: ship, quest: quest, user: @user)
      result = Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, confirmed_quest_ids: [ quest.id ], now: QuestsHelper::NOW)

      assert_equal 5, result.quests.coins
      assert_equal [ row ], result.quests.paid
      row.reload
      assert_not_nil row.confirmed_at
      assert_nil row.coin_transaction_id
      hold = CoinHold.find_by!(kind: "quest_reward")
      assert_equal [ 5, row.id, "Quest: #{quest.title}", "quests" ], [ hold.amount, hold.ship_quest_id, hold.note, hold.created_by ]
      assert_empty ledger

      end_boss
      Coins::Hold.release_boss(@boss)
      entry = ledger.where(kind: "quest_reward").sole
      assert_equal [ 5, "quest:#{quest.id}:ship:#{ship.id}", "Quest: #{quest.title}", "quests", [ "Ship", ship.id ] ],
                   [ entry.amount, entry.idempotency_key, entry.note, entry.created_by, [ entry.reference_type, entry.reference_id ] ]
      assert_equal entry.id, row.reload.coin_transaction_id
    end
  end

  test "a team bonus paid after approval follows the same test at the moment it is paid" do
    Flipper.enable(:team)
    mate = build_user(created_on: D[1])
    team = Team.create!(invite_token: Team.new_token, invite_expires_at: 1.day.from_now)
    TeamMembership.create!(team: team, user: @user, joined_at: Time.utc(2026, 10, 31, 9))
    TeamMembership.create!(team: team, user: mate, joined_at: Time.utc(2026, 10, 31, 9))
    (1..3).each { |day| code(mate, D[day], HOUR) }
    ship = four_hour_days_ship(@project, @user)
    approve(ship)

    hold = CoinHold.find_by!(kind: "team_bonus")
    assert_equal [ "team_bonus:ship:#{ship.id}", 5 ], [ hold.idempotency_key, hold.amount ]
    assert_equal 5, TeamPayout.find_by!(ship_id: ship.id).coins
    assert_equal 0, ledger.where(kind: "team_bonus").count

    # A second player's ship is approved while the boss is alive (its team bonus not yet paid), and the bonus is paid after the boss ended: credited at once.
    second = build_user(created_on: D[1])
    TeamMembership.create!(team: team, user: second, joined_at: Time.utc(2026, 10, 31, 9))
    project2 = make_project(second, name: "Second", hackatime: "second-hack")
    ship2 = four_hour_days_ship(project2, second, hackatime: "second-hack")
    Flipper.disable(:team)
    Ships::Approve.call(ship: ship2, reviewer: @reviewer, approved_seconds: ship2.coded_seconds, now: APPROVED_AT)
    Flipper.enable(:team)
    end_boss
    assert_equal :paid, Teams::PayShip.call(ship2.reload, now: APPROVED_AT).status
    assert_equal 1, CoinTransaction.where(user_id: second.id, kind: "team_bonus").count, "the boss had ended, so the late team bonus is credited at once"
    assert_equal 0, CoinHold.where(ship_id: ship2.id, kind: "team_bonus").count
  end

  # ---- releasing ----

  test "a defeat releases exactly the held amounts with their kinds, keys and references, once the job runs" do
    ship = three_hour_ship
    approve(ship)
    @boss.update_columns(hp: 1, hp_per_hour_milli: 1000)
    ship_damage(users(:new_user), HOUR, boss: @boss)

    perform_enqueued_jobs { assert Bosses::CheckDefeat.call(@boss) }

    assert_predicate @boss.reload, :defeated?
    assert_equal %w[ship_approval streak_bonus], ledger.map(&:kind)
    assert_equal [ 30, 1 ], ledger.map(&:amount)
    assert_equal [ "ship_approval:Ship:#{ship.id}", "streak_bonus:Ship:#{ship.id}" ], ledger.map(&:idempotency_key)
    assert_equal [ [ "Ship", ship.id ] ] * 2, ledger.map { |row| [ row.reference_type, row.reference_id ] }
    assert_equal %w[ship_approval ship_approval], ledger.map(&:created_by)
    assert_equal 31, Coins::Balance.total(@user)
    assert_equal({ base: 30, bonus: 1, quests: 0, total: 31 }, ship.reload.coin_breakdown)
    assert CoinHold.all.all? { |hold| hold.released_at && hold.coin_transaction_id }
    assert_equal ledger.pluck(:id).sort, CoinHold.pluck(:coin_transaction_id).sort
  end

  test "the defeat only queues the release after it has committed: nothing is released inside the defeat itself" do
    approve(three_hour_ship)
    @boss.update_columns(hp: 1, hp_per_hour_milli: 1000)
    ship_damage(users(:new_user), HOUR, boss: @boss)

    assert_enqueued_with(job: ReleaseCoinHoldsJob, args: [ @boss.id ]) { Bosses::CheckDefeat.call(@boss) }
    assert_empty ledger, "the job has not run yet"
  end

  test "a defeat that rolls back queues nothing and releases nothing" do
    approve(three_hour_ship)
    @boss.update_columns(hp: 1, hp_per_hour_milli: 1000)
    ship_damage(users(:new_user), HOUR, boss: @boss)

    assert_no_enqueued_jobs do
      ActiveRecord::Base.transaction do
        Bosses::CheckDefeat.call(@boss)
        raise ActiveRecord::Rollback
      end
    end
    assert_equal 2, CoinHold.waiting.count
  end

  test "a boss that ends without a defeat releases its holds too" do
    approve(three_hour_ship)
    end_boss(defeated: false)
    assert_nil @boss.reload.defeated_at

    assert_equal 2, Coins::Hold.release_boss(@boss)
    assert_equal 31, Coins::Balance.total(@user)
  end

  test "the cutover's hand-over queues the release of the legacy boss" do
    approve(three_hour_ship)
    Boss.where(id: @boss.id).update_all(starts_on: Date.new(2026, 11, 1), ends_on: Date.new(2026, 11, 7), hp_seconds: 100_000 * 3600) # a boss from before the chain
    assert_enqueued_with(job: ReleaseCoinHoldsJob, args: [ @boss.id ]) { Bosses::Cutover.call(now: ENDED_AT) }
    assert_nil @boss.reload.defeated_at
    assert_not_nil @boss.ended_at
  end

  test "a boss that is still alive releases nothing" do
    approve(three_hour_ship)
    assert_equal 0, Coins::Hold.release_boss(@boss)
    assert_equal 0, Coins::Hold.reconcile
    assert_equal 2, CoinHold.waiting.count
  end

  test "releasing twice credits once" do
    approve(three_hour_ship)
    end_boss

    assert_equal 2, Coins::Hold.release_boss(@boss)
    assert_equal 0, Coins::Hold.release_boss(@boss)
    assert_equal 0, Coins::Hold.release_user(@user.id)
    assert_equal 2, ledger.count
    assert_equal 31, Coins::Balance.total(@user)
  end

  test "a hold whose ledger row already exists is stamped without a second row" do
    approve(three_hour_ship)
    hold = CoinHold.find_by!(kind: "ship_approval")
    Coins::Ledger.credit(user: @user, amount: hold.amount, kind: "ship_approval", idempotency_key: hold.idempotency_key, reference: [ "Ship", hold.ship_id ], created_by: "ship_approval")
    end_boss
    Coins::Hold.release_boss(@boss)

    assert_equal 1, ledger.where(kind: "ship_approval").count
    assert_equal ledger.find_by(kind: "ship_approval").id, hold.reload.coin_transaction_id
  end

  test "the reconcile releases a hold the defeat's job missed" do
    approve(three_hour_ship)
    end_boss(defeated: true) # the boss ended but no job ever ran

    assert_equal 2, Coins::Hold.reconcile
    assert_equal 31, Coins::Balance.total(@user)
    assert_equal 0, Coins::Hold.reconcile
  end

  test "the reconcile task wraps itself in a job run and reports what it released" do
    approve(three_hour_ship)
    end_boss
    Rails.application.load_tasks unless Rake::Task.task_defined?("coins:release_holds")
    Rake::Task["coins:release_holds"].reenable
    output = capture_io { Rake::Task["coins:release_holds"].invoke }.first

    assert_includes output, "coins:release_holds released=2"
    assert_equal 31, Coins::Balance.total(@user)
    assert JobRun.exists?(name: "coins:release_holds")
  end

  test "holds from two bosses release independently" do
    ship = three_hour_ship
    approve(ship)
    first = end_boss
    second = make_boss(name: "Mo", spawned_at: ENDED_AT, hp: 100_000)
    project2 = make_project(@user, name: "Second", hackatime: "second")
    code(@user, D[8], HOUR, hackatime: "second")
    ship2 = Ships::Submit.call(project: project2, attributes: ship_attrs, submit: true, now: Time.utc(2026, 11, 21, 12))
    assert_equal second.id, ship2.boss_id
    Ships::Approve.call(ship: ship2, reviewer: @reviewer, approved_seconds: ship2.coded_seconds, now: Time.utc(2026, 11, 22, 12))

    assert_equal [ first.id, first.id, second.id ], CoinHold.order(:id).map(&:boss_id).sort_by { |id| id == first.id ? 0 : 1 }
    Coins::Hold.release_boss(first)

    assert_equal 31, Coins::Balance.total(@user), "only the first boss's coins arrived"
    assert_equal [ second.id ], CoinHold.waiting.map(&:boss_id)
    summary = Coins::Hold.summary(@user)
    assert_equal [ "Mo" ], summary.boss_names
    assert_equal CoinHold.waiting.sum(:amount), summary.total
  end

  test "held coins cannot be spent" do
    approve(three_hour_ship)

    assert_equal 0, Coins::Balance.total(@user)
    assert_equal 0, Shop::Spendable.balance(@user)
    assert_raises(Coins::InsufficientBalance) { Coins::Ledger.debit(user: @user, amount: 1, kind: "purchase", idempotency_key: "spend:held") }
    assert_equal 31, Coins::Hold.summary(@user).total
  end

  test "turning the flag off afterwards still releases the holds that exist" do
    approve(three_hour_ship)
    Flipper.disable(:coin_hold)
    end_boss

    assert_equal 2, Coins::Hold.reconcile
    assert_equal 31, Coins::Balance.total(@user)
  end

  test "turning the flag off stops new holds but leaves existing ones alone" do
    ship = three_hour_ship
    approve(ship)
    Flipper.disable(:coin_hold)
    project2 = make_project(@user, name: "Other", hackatime: "other")
    code(@user, D[9], HOUR, hackatime: "other")
    ship2 = Ships::Submit.call(project: project2, attributes: ship_attrs, submit: true, now: Time.utc(2026, 11, 9, 12))
    Ships::Approve.call(ship: ship2, reviewer: @reviewer, approved_seconds: ship2.coded_seconds, now: APPROVED_AT)

    assert_equal 2, CoinHold.waiting.count
    assert_equal 10, Coins::Balance.total(@user)
  end

  test "an approved ship cannot be reversed in the app, and deleting the ship cancels its holds" do
    # No service moves an approved ship back: Reject, RequestChanges and Withdraw all act only on open ships.
    ship = three_hour_ship
    approve(ship)
    assert_not Ships::Withdraw.call(ship: ship.reload)
    assert_equal :unavailable, Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: "No").status
    assert_equal 2, CoinHold.waiting.count

    ship.destroy! # the only way an approved ship goes away: the holds go with it (ON DELETE CASCADE) and are never released
    assert_equal 0, CoinHold.count
    end_boss
    assert_equal 0, Coins::Hold.reconcile
    assert_empty ledger
  end

  test "the amounts and keys of a held approval equal those of an instant one" do
    Flipper.disable(:coin_hold)
    other = build_user(created_on: D[1])
    instant_project = make_project(other, name: "Same", hackatime: "same-hack")
    (1..3).each { |day| code(other, D[day], HOUR, hackatime: "same-hack") }
    instant = Ships::Submit.call(project: instant_project, attributes: ship_attrs, submit: true, now: Time.utc(2026, 11, 4, 12))
    Ships::Approve.call(ship: instant, reviewer: @reviewer, approved_seconds: instant.coded_seconds, now: APPROVED_AT)
    Flipper.enable(:coin_hold)
    held = three_hour_ship
    approve(held)
    end_boss
    Coins::Hold.release_boss(@boss)

    shape = ->(user, ship) { CoinTransaction.where(user_id: user.id).order(:id).map { |row| [ row.kind, row.amount, row.idempotency_key.sub(ship.id.to_s, "ID"), row.created_by, row.reference_type ] } }
    assert_equal shape.call(other, instant), shape.call(@user, held)
  end

  test "one player's failed release is logged and does not stop the others, and the job is told to retry" do
    ship = three_hour_ship
    approve(ship)
    other = build_user(created_on: D[1])
    other_project = make_project(other, name: "Other", hackatime: "other-hack")
    code(other, D[5], HOUR, hackatime: "other-hack")
    other_ship = Ships::Submit.call(project: other_project, attributes: ship_attrs, submit: true, now: Time.utc(2026, 11, 6, 12))
    Ships::Approve.call(ship: other_ship, reviewer: @reviewer, approved_seconds: other_ship.coded_seconds, now: APPROVED_AT)
    end_boss
    # A key clash makes the first player's release raise (the ledger refuses a different amount under a used key).
    Coins::Ledger.credit(user: @user, amount: 7, kind: "ship_approval", idempotency_key: "ship_approval:Ship:#{ship.id}", reference: ship, created_by: "ship_approval")

    assert_raises(Coins::Hold::PartialRelease) { Coins::Hold.release_boss(@boss) }
    assert_equal 10, Coins::Balance.total(other), "the other player's coins arrived"
    assert_equal 0, Coins::Hold.reconcile, "the reconcile swallows the partial failure and logs it"
    assert_enqueued_with(job: ReleaseCoinHoldsJob, args: [ @boss.id ]) { ReleaseCoinHoldsJob.perform_now(@boss.id) } # retry_on queues the retry
  end

  test "the release job releases a boss's holds and ignores a boss that has not ended or is gone" do
    approve(three_hour_ship)
    ReleaseCoinHoldsJob.perform_now(@boss.id)
    ReleaseCoinHoldsJob.perform_now(0)
    assert_equal 2, CoinHold.waiting.count

    end_boss
    ReleaseCoinHoldsJob.perform_now(@boss.id)
    assert_equal 31, Coins::Balance.total(@user)
  end

  test "the summary lists what waits, by boss, oldest first" do
    approve(three_hour_ship)
    summary = Coins::Hold.summary(@user)
    assert_equal [ 31, [ "Gary" ] ], [ summary.total, summary.boss_names ]
    assert_predicate summary, :any?
    assert_not_predicate Coins::Hold.summary(users(:new_user)), :any?
  end

  test "a second Quests::Bonus call on a held ship writes no second hold, pays nothing more, and leaves the quest used up" do
    Flipper.enable(:quests)
    travel_to(QuestsHelper::NOW) do
      @user = quest_user
      project = make_project(@user)
      code(@user, D[10], 5 * HOUR, hackatime: "space-farm")
      ship = Ships::Submit.call(project: project, attributes: ship_attrs, submit: true)
      quest = make_quest(difficulty: "medium")
      row = ShipQuest.create!(ship: ship, quest: quest, user: @user)
      Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, confirmed_quest_ids: [ quest.id ], now: QuestsHelper::NOW)
      assert_equal 1, CoinHold.where(kind: "quest_reward").count

      again = Quests::Bonus.call(ship: ship.reload, confirmed_quest_ids: [ quest.id ], now: QuestsHelper::NOW)

      assert_empty again.paid
      assert_equal 0, again.coins
      assert_equal 1, CoinHold.where(kind: "quest_reward").count
      assert_predicate row.reload, :confirmed?, "the quest stays used up, not shown as unpaid"
    end
  end

  test "a Teams::PayPending retry while the boss is alive holds the team bonus once and the next scan finds the marker" do
    team = Team.create!(invite_token: Team.new_token, invite_expires_at: 1.day.from_now)
    mate = build_user(created_on: D[1])
    [ @user, mate ].each { |member| TeamMembership.create!(team: team, user: member, joined_at: Time.utc(2026, 10, 31, 9)) }
    (1..3).each { |day| code(mate, D[day], HOUR) }
    ship = four_hour_days_ship(@project, @user)
    approve(ship) # the team flag is off: no bonus yet
    Flipper.enable(:team)

    first = Teams::PayPending.scan(now: APPROVED_AT + 1.hour)
    second = Teams::PayPending.scan(now: APPROVED_AT + 2.hours)

    assert_equal 1, first.paid
    assert_equal 0, second.scanned, "the payout marker is there"
    assert_equal 1, CoinHold.where(ship_id: ship.id, kind: "team_bonus").count
    assert_equal 0, ledger.where(kind: "team_bonus").count
  end

  test "a release that cannot finish for one player leaves that player's hold waiting for a later run and never loops inside one" do
    ship = three_hour_ship
    approve(ship)
    end_boss
    Coins::Ledger.credit(user: @user, amount: 7, kind: "ship_approval", idempotency_key: "ship_approval:Ship:#{ship.id}", reference: ship, created_by: "ship_approval")
    calls = 0
    original = Coins::Hold.method(:release_user)
    counter = ->(*args, **kwargs) { calls += 1; original.call(*args, **kwargs) }
    stub_method(Coins::Hold, :release_user, counter) { assert_raises(Coins::Hold::PartialRelease) { Coins::Hold.release_boss(@boss) } }

    assert_equal 1, calls, "one attempt for the player in this run"
    assert_equal 2, CoinHold.waiting.count
  end
end
