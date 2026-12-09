require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/bosses_helper"

# One coded hour never hits two bosses. A defeat is final, so the ship that brought a boss down can neither hand its hours back by being
# withdrawn nor by being rejected after the fall: either would let the same hours be shipped again onto the successor.
class Ships::BossDoubleHitTest < ActiveSupport::TestCase
  include CoinsHelper
  include ShipsTestSupport
  include BossesHelper

  setup do
    @user = users(:onboarded)
    @reviewer = users(:new_user)
    @today = Date.current
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30, time_zone: "UTC")
    # 2 HP at 1 HP an hour: two shipped hours kill it.
    @first = make_boss(name: "First", hp: 2, hp_per_hour_milli: 1_000, spawned_at: Time.current - 2.days)
    @project = make_project(@user)
    code(@user, @today - 1, 3 * HOUR)
  end

  # Ships the 3 coded hours: the ship that kills the first boss.
  def killing_ship
    ship = submit_ship(@project)
    assert ship.persisted? && ship.status_submitted?, ship.errors.full_messages.to_sentence
    assert_equal @first.id, ship.boss_id
    assert_predicate @first.reload, :defeated?
    ship
  end

  def reject(ship) = Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: [ "Not yet" ])

  def approve(ship, seconds) = Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: seconds, reduction_reason: "Fewer hours")

  # Everything every boss was dealt, in raw shipped seconds: must never exceed the hours the player coded.
  def raw_damage_everywhere = Boss.all.sum { |boss| Bosses::Damage.raw_seconds(boss) }

  # The hours cannot be put on another ship: a ship still waiting blocks the project (AlreadyOpen), a decided one has used the window up (NoHours).
  def assert_shipped_again_is_refused(refusal = Ships::Submit::NoHours)
    assert_raises(refusal) { submit_ship(@project) }
    assert_equal 0, Ships::Window.call(@project).seconds
  end

  # ---- the killing ship ----

  test "the ship that killed the boss cannot be withdrawn, so its hours cannot hit the successor" do
    ship = killing_ship
    successor = Boss.live.first

    error = assert_raises(Ships::Withdraw::BossDefeated) { Ships::Withdraw.call(ship: ship) }

    assert_equal "This ship helped defeat a boss, so it counts for good. Ship your next hours as a new ship.", error.message
    assert_equal "submitted", ship.reload.status
    assert_shipped_again_is_refused
    assert_equal 3 * HOUR, Bosses::Damage.raw_seconds(@first)
    assert_equal 0, Bosses::Damage.raw_seconds(successor)
    assert_equal 3 * HOUR, raw_damage_everywhere
  end

  test "a refused withdrawal changes nothing and announces nothing" do
    ship = killing_ship
    names = []
    subscriber = ActiveSupport::Notifications.subscribe("ship_withdrawn.battletown") { |*args| names << args.last }

    assert_raises(Ships::Withdraw::BossDefeated) { Ships::Withdraw.call(ship: ship) }

    assert_empty names
    assert_equal "submitted", ship.reload.status
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  test "hours from another project still ship onto the successor at their own size" do
    killing_ship
    successor = Boss.live.first
    assert_raises(Ships::Withdraw::BossDefeated) { Ships::Withdraw.call(ship: Ship.find_by!(boss_id: @first.id)) }
    second = make_project(@user, name: "Second", hackatime: "second-proj")
    code(@user, @today, 2 * HOUR, hackatime: "second-proj")

    again = submit_ship(second)

    assert again.persisted?, again.errors.full_messages.to_sentence
    assert_equal successor.id, again.boss_id
    assert_equal 2 * HOUR, again.coded_seconds
    assert_equal 5 * HOUR, raw_damage_everywhere
  end

  # ---- a ship that did not deal the killing blow itself ----

  test "any ship on a boss that has since fallen is kept, not only the one that dealt the last hit" do
    @first.update!(hp: 5) # hp 5 at 1 HP an hour needs five shipped hours
    ship = submit_ship(@project) # 3 hours: not a kill
    assert_nil @first.reload.defeated_at
    other = build_user
    other_project = make_project(other, name: "Other", hackatime: "other-proj")
    code(other, @today - 1, 2 * HOUR, hackatime: "other-proj")
    assert submit_ship(other_project).persisted? # 2 more hours: the boss falls
    assert_predicate @first.reload, :defeated?

    assert_raises(Ships::Withdraw::BossDefeated) { Ships::Withdraw.call(ship: ship) }

    assert_equal "submitted", ship.reload.status
    assert_equal 0, Ships::Window.call(@project).seconds
    assert_equal 5 * HOUR, raw_damage_everywhere
  end

  # ---- staff reject ----

  test "a ship sent back for changes after its boss fell keeps its place in the kill, and its hours are free to ship again" do
    ship = killing_ship

    result = reject(ship)

    assert_predicate result, :changes_needed?
    ship.reload
    assert_equal "changes_needed", ship.status
    assert ship.boss_counted
    assert_not ship.hours_spent
    assert_equal 3 * HOUR, Ships::Window.call(@project).seconds, "changes needed never costs the player their hours"
    assert_equal 3 * HOUR, Bosses::Damage.raw_seconds(@first), "the fallen boss keeps the damage that brought it down"
    assert_equal 0, Bosses::Damage.raw_seconds(Boss.live.first)
    assert_predicate @first.reload, :defeated?
  end

  test "the fixed ship deals no second hit for the hours the fallen boss already counted, and is paid as usual" do
    reject(killing_ship)
    successor = Boss.live.first

    again = submit_ship(@project)

    assert again.persisted?, again.errors.full_messages.to_sentence
    assert_equal 3 * HOUR, again.coded_seconds
    assert_equal 3 * HOUR, again.boss_hit_seconds
    assert_equal successor.id, again.boss_id
    assert_equal 0, Bosses::Damage.raw_seconds(successor), "the same hours never hit a second boss"
    assert_equal 3 * HOUR, raw_damage_everywhere
    approve(again, 3 * HOUR)
    assert_operator CoinTransaction.where(user_id: @user.id, kind: "ship_approval").sum(:amount), :>, 0, "the re-sent hours earn coins"
    assert_equal 3 * HOUR, raw_damage_everywhere
  end

  test "hours coded after a sent-back kill deal damage to the next boss, the old ones do not" do
    reject(killing_ship)
    code(@user, @today, 1 * HOUR)
    successor = Boss.live.first

    again = submit_ship(@project)

    assert_equal 4 * HOUR, again.coded_seconds
    assert_equal 3 * HOUR, again.boss_hit_seconds
    assert_equal HOUR, Bosses::Damage.raw_seconds(successor)
    assert_equal 4 * HOUR, raw_damage_everywhere
  end

  test "the kill credit and the slayer badge stay with a ship sent back after the fall" do
    ship = killing_ship
    assert_equal 1, Bosses::Damage.slain_count(@user, slayer_seconds: 3 * HOUR)

    reject(ship)

    assert_equal 1, Bosses::Damage.slain_count(@user, slayer_seconds: 3 * HOUR)
    assert_equal 3 * HOUR, Bosses::Damage.all_time_for_user(@user)
  end

  test "a ship rejected while its boss is still live gives its hours back, and the re-ship counts once" do
    @first.update!(hp: 10)
    ship = submit_ship(@project)
    assert_nil @first.reload.defeated_at

    reject(ship)

    assert_not ship.reload.hours_spent
    assert_equal 0, Bosses::Damage.raw_seconds(@first), "a rejected ship deals no damage"
    again = submit_ship(@project)
    assert_equal @first.id, again.boss_id
    assert_equal 3 * HOUR, raw_damage_everywhere
  end

  test "a ship rejected before its boss fell stays free even if the boss falls afterwards" do
    @first.update!(hp: 10)
    ship = submit_ship(@project)
    reject(ship)
    again = submit_ship(@project)
    other = build_user
    other_project = make_project(other, name: "Other", hackatime: "other-proj")
    code(other, @today - 1, 8 * HOUR, hackatime: "other-proj")
    assert submit_ship(other_project).persisted?
    assert_predicate @first.reload, :defeated?

    assert_not ship.reload.hours_spent, "it was already rejected when the boss fell, so it never counted toward the fall"
    assert_equal "submitted", again.reload.status
    assert_equal 11 * HOUR, raw_damage_everywhere
  end

  # ---- staff approve ----

  test "approving the killing ship with fewer hours does not give the rest back" do
    ship = killing_ship

    result = approve(ship, HOUR)

    assert_predicate result, :approved?
    assert_shipped_again_is_refused
    assert_equal HOUR, raw_damage_everywhere, "the boss stays defeated and the rest of the window is gone, never reshipped"
    assert_equal 0, Bosses::Damage.raw_seconds(Boss.live.first)
  end

  test "an approved ship can be neither withdrawn nor rejected, and approval pays once" do
    ship = killing_ship
    approve(ship, 3 * HOUR)
    coins = CoinTransaction.where(user_id: @user.id).sum(:amount)
    assert_operator coins, :>, 0

    assert_not Ships::Withdraw.call(ship: ship)
    assert_equal :unavailable, reject(ship).status
    assert_equal :unavailable, approve(ship, 3 * HOUR).status
    assert_shipped_again_is_refused

    assert_equal coins, CoinTransaction.where(user_id: @user.id).sum(:amount)
    assert_equal "approved", ship.reload.status
    assert_not ship.hours_spent
  end

  # ---- what still works ----

  test "a ship on a live boss that has not fallen can still be withdrawn and gives its hours back" do
    @first.update!(hp: 10)
    ship = submit_ship(@project)

    assert Ships::Withdraw.call(ship: ship)

    assert_equal "withdrawn", ship.reload.status
    assert_equal 0, Bosses::Damage.raw_seconds(@first)
    again = submit_ship(@project)
    assert_equal @first.id, again.boss_id
    assert_equal 3 * HOUR, again.coded_seconds
    assert_equal 3 * HOUR, raw_damage_everywhere
  end

  test "a draft can always be discarded" do
    draft = submit_ship(@project, submit: false)
    assert_predicate draft, :withdrawable?

    assert Ships::Withdraw.call(ship: draft)
    assert_equal "withdrawn", draft.reload.status
  end

  test "an honest flow keeps the Boss slayer badge and the ship counts" do
    ship = killing_ship

    assert_raises(Ships::Withdraw::BossDefeated) { Ships::Withdraw.call(ship: ship) }

    assert_equal 1, Bosses::Damage.slain_count(@user, slayer_seconds: HOUR)
    assert_equal 3 * HOUR, Bosses::Damage.all_time_for_user(@user)
    assert_equal 1, Ship.where(user_id: @user.id, status: Ship::WINDOW_STATUSES).count
  end

  test "a ship from before the chain with no boss can still be withdrawn" do
    legacy = ship_damage(@user, 3 * HOUR, boss: nil)

    assert Ships::Withdraw.call(ship: legacy)
  end

  # ---- the page's own view of it ----

  test "counts_for_good? and withdrawable? follow the boss" do
    ship = killing_ship
    assert_predicate ship, :counts_for_good?
    assert_not_predicate ship, :withdrawable?

    live = ship_damage(build_user, HOUR)
    assert_not_predicate live, :counts_for_good?
    assert_predicate live, :withdrawable?
  end
end
