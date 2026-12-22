require "test_helper"
require_relative "../../support/ship_events_helper"
require_relative "../../support/shop_helper"

class ShipEventsClaimTest < ActiveSupport::TestCase
  include ShipEventsHelper
  include ShopTestHelper

  setup do
    @user = users(:onboarded)
    @event = make_event
    Flipper.enable(:ship_event)
    travel_to EVENT_START + 2.days
  end

  def earn!(user = @user) = make_event_ship(user, status: "submitted", coded: 5 * 3600, submitted_at: EVENT_START + 1.day)

  test "an earned sticker is claimed as a free order of its own kind, with its address, in one go" do
    earn!
    offer_addresses!(@user, ShipEvents::Claim::DRAFT_KEY, [ hca_address("addr_event") ])
    order = ShipEvents::Claim.call(user: @user, address_id: "addr_event", address_required: true)
    assert_equal "event_sticker", order.kind
    assert_equal 0, order.coins
    assert_equal "event_sticker", order.prize_key
    assert_equal "event_sticker:ship_week_1", order.idempotency_key
    assert order.address, "the address is attached in the same transaction"
    assert_equal :claimed, progress_for(@user, now: Time.current).state
    assert_empty CoinTransaction.where(user: @user, kind: "purchase"), "no coins move"
  end

  test "a posted sticker with no address chosen is refused and nothing is written" do
    earn!
    assert_no_difference "Order.count" do
      assert_raises(Orders::AddressError) { ShipEvents::Claim.call(user: @user, address_id: "", address_required: true) }
    end
  end

  test "a digital prize is claimed without an address" do
    earn!
    ShopItem.find_by!(key: "event_sticker").update!(requires_shipping: false)
    order = ShipEvents::Claim.call(user: @user)
    assert_nil order.address
  end

  test "a second claim is refused, whatever the address, and makes no second order" do
    earn!
    ShipEvents::Claim.call(user: @user)
    assert_no_difference "Order.count" do
      assert_raises(ShipEvents::AlreadyClaimed) { ShipEvents::Claim.call(user: @user) }
    end
  end

  test "the unique index backs it up: a racing second order is turned into already claimed" do
    earn!
    ShipEvents::Claim.call(user: @user)
    duplicate = Order.new(user: @user, prize_key: "event_sticker", prize_name: "x", coins: 0, kind: "event_sticker", idempotency_key: @event.order_key)
    assert_raises(ActiveRecord::RecordNotUnique) { duplicate.save! }
  end

  test "claiming before it is earned is refused and writes nothing, one second short too" do
    assert_no_difference "Order.count" do
      error = assert_raises(ShipEvents::NotEarned) { ShipEvents::Claim.call(user: @user) }
      assert_match(/Ship 5 hours/, error.message)
      make_event_ship(@user, status: "submitted", coded: 5 * 3600 - 1)
      assert_raises(ShipEvents::NotEarned) { ShipEvents::Claim.call(user: @user) }
    end
  end

  test "a ship sent back for changes earns it, a withdrawn one does not" do
    ship = make_event_ship(@user, status: "withdrawn", coded: 5 * 3600)
    assert_raises(ShipEvents::NotEarned) { ShipEvents::Claim.call(user: @user) }
    ship.update_columns(status: "changes_needed", rejection_reason: "Needs work", reviewed_at: Time.current)
    assert_equal "event_sticker", ShipEvents::Claim.call(user: @user).kind
  end

  test "a staff grant earns it, with no ships" do
    ShipEvents::Grant.call(event: @event, person: @user.email, by: users(:new_user), note: "Sent back, shipped again after the end")
    order = ShipEvents::Claim.call(user: @user)
    assert_equal "event_sticker", order.kind
  end

  test "claiming stays open after the event ends, for someone who shipped in time" do
    make_event_ship(@user, status: "submitted", coded: 5 * 3600, submitted_at: EVENT_END - 1.hour)
    travel_to EVENT_END + 3.days
    assert_equal "event_sticker", ShipEvents::Claim.call(user: @user).kind
  end

  test "it is refused while the flag is off, and writes nothing" do
    earn!
    Flipper.disable(:ship_event)
    assert_no_difference "Order.count" do
      assert_raises(Shop::ItemUnavailable) { ShipEvents::Claim.call(user: @user) }
    end
  end

  test "with no event, or the prize archived, there is nothing to claim" do
    earn!
    ShopItem.find_by!(key: "event_sticker").update!(active: false)
    assert_raises(Shop::ItemUnavailable) { ShipEvents::Claim.call(user: @user) }
    ShopItem.find_by!(key: "event_sticker").update!(active: true)
    @event.destroy
    assert_raises(Shop::ItemUnavailable) { ShipEvents::Claim.call(user: @user) }
  end

  test "it can be claimed before identity is verified, and the free signup sticker is a separate claim" do
    earn!
    assert_not_equal "verified", @user.verification_status
    ShipEvents::Claim.call(user: @user)
    unlock_sticker!(@user)
    Shop::ClaimSticker.call(user: @user)
    assert_equal %w[event_sticker signup_sticker], Order.where(user: @user).order(:kind).pluck(:kind)
  end

  test "a purchase cannot take the claim's idempotency key" do
    give_coins(@user, 1000)
    assert_raises(Shop::KeyConflict) { Shop::Purchase.call(user: @user, prize_key: "tshirt", idempotency_key: @event.order_key) }
  end

  test "the claim is a letter-mail order, so the team sends it with the free stickers" do
    earn!
    order = ShipEvents::Claim.call(user: @user)
    assert order.letter_mail?
    assert order.free_claim?
    assert_not order.options_changeable_by?("buyer")
  end

  test "the event prize cannot be bought, listed or picked as a goal" do
    give_coins(@user, 1000)
    assert_raises(Shop::FreeItem) { Shop::Purchase.call(user: @user, prize_key: "event_sticker", idempotency_key: SecureRandom.hex(8)) }
    assert_not_includes Prize.paid.map(&:key), "event_sticker"
    assert_includes Prize.event_prizes.map(&:key), "event_sticker"
    @user.prize_key = "event_sticker"
    assert_not @user.valid?
  end
end

class ShipEventsGrantTest < ActiveSupport::TestCase
  include ShipEventsHelper

  setup do
    @event = make_event
    @staff = users(:new_user)
    @user = users(:onboarded)
  end

  test "granting by email or id records who and when, and writes an audit row" do
    grant = nil
    assert_difference "AdminAuditEvent.where(action: 'ship_event_granted').count", 1 do
      grant = ShipEvents::Grant.call(event: @event, person: @user.email.upcase, by: @staff, note: "  Edge   case ")
    end
    assert_equal @user, grant.user
    assert_equal @staff, grant.granted_by
    assert_equal "Edge case", grant.note
    assert grant.created_at
    event = AdminAuditEvent.where(action: "ship_event_granted").last
    assert_equal @staff.id, event.actor_id
    assert_equal @event.id, event.metadata["ship_event_id"]
  end

  test "granting twice, or to nobody, is refused and writes no audit row" do
    ShipEvents::Grant.call(event: @event, person: @user.id.to_s, by: @staff)
    assert_no_difference "AdminAuditEvent.count" do
      assert_raises(ShipEvents::Grant::Invalid) { ShipEvents::Grant.call(event: @event, person: @user.email, by: @staff) }
      assert_raises(ShipEvents::Grant::Invalid) { ShipEvents::Grant.call(event: @event, person: "nobody@example.test", by: @staff) }
      assert_raises(ShipEvents::Grant::Invalid) { ShipEvents::Grant.call(event: @event, person: "", by: @staff) }
    end
  end
end
