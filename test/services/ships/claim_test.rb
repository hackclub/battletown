require "test_helper"
require_relative "../../support/ships_test_support"

# The review queue's soft lock: who has a waiting ship open, for how long, and which ship "Review next" gives a reviewer.
class Ships::ClaimTest < ActiveSupport::TestCase
  include ShipsTestSupport

  NOW = Time.utc(2026, 11, 20, 12)

  setup do
    @amy = User.create!(hca_uid: "ident!claim-amy", display_name: "Amy Staff")
    @ben = User.create!(hca_uid: "ident!claim-ben", display_name: "Ben Staff")
  end

  # A ship of `status` by its own teen, sent `days` ago.
  def a_ship(days:, status: "submitted", owner: nil)
    owner ||= User.create!(hca_uid: "ident!claim-teen-#{SecureRandom.hex(4)}", display_name: "Teen")
    project = Project.create!(user: owner, name: "Thing #{SecureRandom.hex(2)}", kind: "game")
    extra = status == "approved" ? { approved_seconds: 3600, reviewed_at: NOW } : {}
    insert_ship_sql!(raw_ship_values(owner, project, status: status, submitted_at: NOW - days.days, **extra))
    Ship.where(project_id: project.id).sole
  end

  def holder(ship) = ship.reload.claimed_by_id

  test "a free waiting ship is claimed, the claim refreshes for its holder, and it lapses after 15 minutes" do
    ship = a_ship(days: 1)
    assert Ships::Claim.acquire(ship, @amy, now: NOW)
    assert_equal @amy.id, ship.claimed_by_id
    assert Ships::Claim.live?(ship, now: NOW + 14.minutes)
    assert_equal NOW + 15.minutes, Ships::Claim.expires_at(ship, now: NOW)
    assert_not Ships::Claim.live?(ship, now: NOW + 15.minutes)

    assert Ships::Claim.acquire(ship, @amy, now: NOW + 10.minutes)
    assert_equal NOW + 10.minutes, ship.reload.claimed_at
  end

  test "a live claim keeps others out until it lapses, unless they take it over" do
    ship = a_ship(days: 1)
    Ships::Claim.acquire(ship, @amy, now: NOW)
    assert Ships::Claim.held_by_other?(ship, @ben, now: NOW + 1.minute)
    assert_not Ships::Claim.held_by_other?(ship, @amy, now: NOW + 1.minute)

    assert_not Ships::Claim.acquire(ship, @ben, now: NOW + 14.minutes)
    assert_equal @amy.id, holder(ship)
    assert Ships::Claim.acquire(ship, @ben, now: NOW + 16.minutes), "a lapsed claim is free"
    assert_equal @ben.id, holder(ship)
    assert Ships::Claim.acquire(ship, @amy, force: true, now: NOW + 17.minutes), "taking over"
    assert_equal @amy.id, holder(ship)
  end

  test "never on the reviewer's own ship, and never on a ship that is not waiting" do
    own = a_ship(days: 1, owner: @amy)
    assert_not Ships::Claim.acquire(own, @amy, force: true, now: NOW)
    assert_nil holder(own)
    decided = a_ship(days: 1, status: "approved")
    assert_not Ships::Claim.acquire(decided, @amy, force: true, now: NOW)
    assert_nil holder(decided)
    assert_not Ships::Claim.live?(decided.tap { |ship| ship.update_columns(claimed_by_id: @ben.id, claimed_at: NOW) }, now: NOW)
  end

  test "a reviewer may hold several claims: taking a second ship never drops the first" do
    first, second = a_ship(days: 2), a_ship(days: 1)
    Ships::Claim.acquire(first, @amy, now: NOW)
    Ships::Claim.acquire(second, @amy, now: NOW + 1.minute)
    assert_equal @amy.id, holder(first)
    assert_equal @amy.id, holder(second)
    Ships::Claim.next_for(@amy, now: NOW + 2.minutes)
    assert_equal @amy.id, holder(first), "Review next does not drop it either"
  end

  test "next gives the oldest waiting ship nobody holds (not the reviewer's own, not one they hold, not skipped) and claims it" do
    own = a_ship(days: 9, owner: @amy)
    held = a_ship(days: 8).tap { |ship| Ships::Claim.acquire(ship, @ben, now: NOW) }
    skipped = a_ship(days: 7)
    a_ship(days: 6, status: "approved")
    oldest_free = a_ship(days: 5)
    newer = a_ship(days: 1)

    picked = Ships::Claim.next_for(@amy, skip: [ skipped.id ], now: NOW + 1.minute)
    assert_equal oldest_free, picked
    assert_equal @amy.id, holder(oldest_free)
    assert_nil holder(own)
    assert_equal @ben.id, holder(held)

    assert_equal newer, Ships::Claim.next_for(@amy, skip: [ skipped.id ], now: NOW + 2.minutes), "never the ship Amy already holds"
    assert_equal @amy.id, holder(oldest_free), "and she keeps it"
    assert_equal held, Ships::Claim.next_for(@amy, skip: [ skipped.id ], now: NOW + 16.minutes), "Ben's claim lapsed, so his ship is free"
    assert_equal skipped, Ships::Claim.next_for(@amy, now: NOW + 17.minutes), "without the skip list the skipped ship is offered again"
  end

  test "next returns nil when nothing is left, and the reasons add up to the waiting ships, each ship counted once" do
    a_ship(days: 5, owner: @amy)
    held_and_skipped = a_ship(days: 4).tap { |ship| Ships::Claim.acquire(ship, @ben, now: NOW) }
    mine = a_ship(days: 3).tap { |ship| Ships::Claim.acquire(ship, @amy, now: NOW) }
    skipped = a_ship(days: 2)
    lapsed_and_skipped = a_ship(days: 1).tap { |ship| Ships::Claim.acquire(ship, @ben, now: NOW - 20.minutes) }
    skip = [ held_and_skipped.id, skipped.id, lapsed_and_skipped.id ]

    assert_nil Ships::Claim.next_for(@amy, skip: skip, now: NOW)
    counts = Ships::Claim.blocked_counts(@amy, skip: skip, now: NOW)
    assert_equal({ waiting: 5, held: 1, mine: 1, skipped: 2, own: 1 }, counts)
    assert_equal counts[:waiting], counts.except(:waiting).values.sum
    assert mine
  end

  test "release lets go, and a reviewer can only release their own claim" do
    ship = a_ship(days: 1)
    Ships::Claim.acquire(ship, @amy, now: NOW)
    Ships::Claim.release(ship, reviewer: @ben)
    assert_equal @amy.id, holder(ship)
    Ships::Claim.release(ship, reviewer: @amy)
    assert_nil holder(ship)
    assert_nil ship.claimed_at
  end

  test "deleting the staff member forgets their claim" do
    ship = a_ship(days: 1)
    Ships::Claim.acquire(ship, @amy, now: NOW)
    @amy.delete
    assert_nil holder(ship)
    assert_equal "submitted", ship.status
  end
end
