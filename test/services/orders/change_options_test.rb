require "test_helper"
require_relative "../../support/sticker_helper"
require_relative "../../support/orders_helper"
require_relative "../../support/shop_options_helper"

# Changing the choices on an unsent order and settling the price difference through the ledger (plans/shop-options.md, 4 and 11.3). Item "tshirt"
# costs 50: Colour Black +0 / Red +5, Size S +0 / M +0 / L +10.
class Orders::ChangeOptionsTest < ActiveSupport::TestCase
  include StickerTestHelper
  include OrdersTestHelper
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 200)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
  end

  teardown { teardown_orders_world }

  def place(picks = { "colour" => "black", "size" => "m" }, user: @buyer, key: "k#{SecureRandom.hex(4)}")
    Shop::Purchase.call(user: user, prize_key: "tshirt", idempotency_key: key, options: picks)
  end

  def change(order, picks, by: @buyer, as: :buyer, revision: nil, **rest)
    Orders::ChangeOptions.call(order: order, by: by, as: as, options: picks, expected_revision: revision || order.reload.options_revision, **rest)
  end

  def staff_change(order, picks, **rest) = change(order, picks, by: @staff, as: :staff, **rest)

  def ledger_for(order) = CoinTransaction.where(reference_type: "Order", reference_id: order.id).order(:id)

  # What every writer must keep true, checked after every case.
  def assert_invariants(order, open: true)
    order.reload
    assert_equal order.base_price + order.current_option_selections.sum(:coins_delta), order.coins, "coins is the base plus the current deltas"
    assert_equal order.coins, -ledger_for(order).sum(:amount), "the ledger holds exactly what the order holds" if open
    assert_equal 0, order.current_option_selections.reorder(nil).group(:shop_option_group_id).count.values.count { |count| count > 1 }, "one current pick per group"
    ledger_for(order).each do |row|
      assert_includes %w[purchase refund], row.kind
      assert_equal(row.kind == "purchase" ? -1 : 1, row.amount <=> 0)
    end
  end

  # ---- the settlement table ----

  test "1: asking for what the order already holds changes nothing: no event, no ledger row, whatever the revision says" do
    order = place
    result = change(order, { "colour" => "black", "size" => "m" }, revision: 7)

    assert_predicate result, :unchanged?
    assert_nil result.event
    assert_equal [ 0, 50 ], [ order.reload.options_revision, order.coins ]
    assert_equal 1, ledger_for(order).count
    assert_invariants order
  end

  test "2: a dearer choice is one more debit, the order and its history follow, and the revision moves" do
    order = place
    result = change(order, { "colour" => "red" })

    assert_predicate result, :changed?
    assert_equal [ 55, 50, 1 ], [ order.coins, order.base_coins, order.options_revision ]
    debit = ledger_for(order).last
    assert_equal [ -5, "purchase", "shop:options:#{order.id}:1", "shop" ], [ debit.amount, debit.kind, debit.idempotency_key, debit.created_by ]
    event = result.event
    assert_equal [ "options_changed", "buyer", nil, 1, 5, "requested", "requested" ], [ event.action, event.actor_kind, event.actor_id, event.options_revision, event.coins_change, event.from_status, event.to_status ]
    assert_equal 145, Coins::Balance.total(@buyer)
    assert_equal "Red / M", order.options_text, "the caller's order shows the change straight away"
    assert_invariants order
  end

  test "3: not enough coins for the extra: refused with how many more, and nothing at all is written" do
    CoinTransaction.where(user: @buyer, kind: "adjustment").delete_all
    give_coins(@buyer, 54) # the order below took 50 of them; 4 left
    order = place
    assert_equal 4, Coins::Balance.total(@buyer)

    error = assert_raises(Shop::InsufficientCoins) { change(order, { "colour" => "red", "size" => "l" }) } # +15
    assert_match(/You don't have enough coins for that change\. You need 11 more\./, error.message)
    order.reload
    assert_equal [ 0, 50, 0 ], [ order.options_revision, order.coins, OrderEvent.where(order: order, action: "options_changed").count ]
    assert_equal 1, ledger_for(order).count
    assert_equal %w[m], order.current_option_selections.where(group_key: "size").pluck(:option_key)
    assert_equal 4, Coins::Balance.total(@buyer)
    assert_invariants order
  end

  test "4: a cheaper choice is a refund of the difference, allowed with no coins at all" do
    order = place({ "colour" => "red", "size" => "m" })
    CoinTransaction.where(user: @buyer, kind: "adjustment").delete_all
    assert_equal(-55, Coins::Balance.total(@buyer))

    result = change(order, { "colour" => "black" })

    assert_equal 50, order.coins
    credit = ledger_for(order).last
    assert_equal [ 5, "refund", "shop:options:#{order.id}:1" ], [ credit.amount, credit.kind, credit.idempotency_key ]
    assert_equal(-5, result.event.coins_change)
    assert_invariants order
  end

  test "5: staff on a held order need the extra-charge tick; without it nothing is written, with it the debit, event and audit follow" do
    order = place
    staff_do("Hold", order)

    error = assert_raises(Orders::Invalid) { staff_change(order, { "colour" => "red", "size" => "l" }) }
    assert_match(/Tick the box to confirm the extra charge of 15 coins/, error.message)
    assert_equal [ 0, 50 ], [ order.reload.options_revision, order.coins ]

    result = staff_change(order, { "colour" => "red", "size" => "l" }, confirm_extra: true, note: "Customer asked by email")
    assert_equal 65, order.coins
    assert_equal [ "staff", @staff.id, 15, "Customer asked by email", "on_hold" ], result.event.values_at(:actor_kind, :actor_id, :coins_change, :note, :to_status)
    audit = AdminAuditEvent.where(action: "order_options_changed").sole
    assert_equal @staff.id, audit.actor_id
    assert_equal({ "order_id" => order.id, "options_revision" => 1, "coins_before" => 50, "coins_after" => 65, "coins_change" => 15, "groups_changed" => "colour size", "groups_changed_count" => 2 }, audit.metadata)
    assert_empty AdminAudit::Metadata.problems(audit.metadata)
    assert_equal "staff", ledger_for(order).last.created_by
    assert_invariants order
  end

  test "6: staff lowering the total need no tick" do
    order = place({ "colour" => "red", "size" => "l" })
    result = staff_change(order, { "colour" => "black", "size" => "s" })

    assert_equal [ 50, -15 ], [ order.coins, result.event.coins_change ]
    assert_equal 15, ledger_for(order).last.amount
    assert_invariants order
  end

  test "7: a buyer cannot change an order that is on hold, however they got the form" do
    order = place
    staff_do("Hold", order)
    assert_raises(Orders::NotAllowed) { change(order, { "colour" => "red" }) }
    assert_equal 0, order.reload.options_revision
  end

  test "8: nothing can be changed once the order is sent or finished, by anyone" do
    %w[shipped fulfilled cancelled refunded].each do |status|
      order = order_with_choices_in(status)
      [ [ @buyer, :buyer ], [ @staff, :staff ] ].each do |who, actor|
        error = assert_raises(Orders::NotAllowed, "#{actor} on #{status}") { change(order, { "colour" => "red" }, by: who, as: actor, confirm_extra: true) }
        assert_match(/can't be changed any more/, error.message)
      end
      assert_equal [ 0, 50 ], [ order.reload.options_revision, order.coins ], status
    end
  end

  test "9: there and back again is two ledger rows netting to zero, and a later cancel refunds the held total once" do
    order = place
    change(order, { "colour" => "red" })
    change(order, { "colour" => "black" })

    assert_equal [ 50, 2 ], [ order.coins, order.options_revision ]
    assert_equal [ -50, -5, 5 ], ledger_for(order).pluck(:amount)
    assert_invariants order

    Orders::Cancel.call(order: order, by: @buyer, as: :buyer)
    assert_equal 0, ledger_for(order).sum(:amount)
    assert_equal 1, ledger_for(order).where(kind: "refund", idempotency_key: "shop:refund:#{order.id}").count
    assert_equal 200, Coins::Balance.total(@buyer)
  end

  test "10: a dearer change then a buyer cancel refunds the whole total" do
    order = place
    change(order, { "colour" => "red", "size" => "l" })
    assert_equal 65, order.coins

    Orders::Cancel.call(order: order, by: @buyer, as: :buyer)
    assert_equal 65, ledger_for(order).where(kind: "refund", idempotency_key: "shop:refund:#{order.id}").sole.amount
    assert_equal 0, ledger_for(order).sum(:amount)
    assert_equal 200, Coins::Balance.total(@buyer)
  end

  test "11: a staff cancel of a changed order refunds what is held" do
    order = place({ "colour" => "red" })
    staff_change(order, { "size" => "l" }, confirm_extra: true)
    staff_do("Cancel", order, reason_code: "buyer_request")
    assert_equal 0, ledger_for(order).sum(:amount)
    assert_equal 200, Coins::Balance.total(@buyer)
  end

  test "11b: a refund after the parcel went is also the held total" do
    order = place
    change(order, { "colour" => "red" })
    staff_do("Ship", order, tracking: { carrier: "ups", number: "1Z999AA10123456784" })
    staff_do("Refund", order, reason_code: "other")
    assert_equal 55, ledger_for(order).where(kind: "refund", idempotency_key: "shop:refund:#{order.id}").sole.amount
    assert_equal 200, Coins::Balance.total(@buyer)
  end

  test "12: a later change of the item's price does not re-price the order: the base is the base at order time" do
    order = place
    ShopItem.find_by!(key: "tshirt").update!(coins: 80)
    change(order, { "colour" => "red" })

    assert_equal [ 55, 50 ], [ order.coins, order.base_coins ]
    assert_invariants order
  end

  test "13: an option kept keeps the price it was agreed at, whatever staff did to it since; a new one is priced now" do
    order = place({ "colour" => "red" })
    @shop.red.update!(coins_delta: 9)
    change(order, { "size" => "l" })

    assert_equal 65, order.coins, "base 50 + Red at its agreed +5 + L at +10"
    assert_equal [ 5, 10 ], order.current_option_selections.order(:group_position).pluck(:coins_delta)
    assert_equal "Colour", order.current_option_selections.first.group_label
    assert_equal 0, order.current_option_selections.first.revision, "an unchanged group is left alone"
    assert_invariants order
  end

  test "14: an order from before options (no rows, no base) can receive a choice, and then has a base" do
    legacy = Order.create!(user: @buyer, prize_key: "tshirt", prize_name: "8BitDo Pro 2", coins: 50, kind: "purchase", idempotency_key: "legacy")
    Coins::Ledger.debit(user: @buyer, amount: 50, kind: "purchase", reference: legacy, idempotency_key: "shop:purchase:legacy")
    assert_nil legacy.base_coins
    assert_nil legacy.options_text

    change(legacy, { "colour" => "red" })

    assert_equal [ 55, 50, 1 ], [ legacy.coins, legacy.base_coins, legacy.options_revision ]
    assert_equal [ [ "colour", "red" ] ], legacy.current_signature
    assert_invariants legacy
  end

  test "15: a buyer who cannot spend cannot go dearer (staff get the staff wording), but can always go cheaper" do
    order = place({ "colour" => "red" })
    @buyer.update_columns(verification_status: "needs_submission")

    assert_raises(Shop::NotVerified) { change(order, { "size" => "l" }) }
    error = assert_raises(Orders::Invalid) { staff_change(order, { "size" => "l" }, confirm_extra: true) }
    assert_match(/The buyer can't spend coins yet/, error.message)
    assert_equal 0, order.reload.options_revision

    change(order, { "colour" => "black" })
    assert_equal 50, order.coins
    assert_invariants order
  end

  test "16: a wrong expected total is refused and nothing is written" do
    order = place
    error = assert_raises(Shop::PriceChanged) { change(order, { "colour" => "red" }, expected_coins: 50) }
    assert_equal "The price of these choices changed. Check the new total and try again.", error.message, "its own words, not the purchase's"
    assert_raises(Shop::PriceChanged) { change(order, { "colour" => "red" }, expected_coins: "lots") }
    assert_equal [ 0, 50, 1 ], [ order.reload.options_revision, order.coins, ledger_for(order).count ]

    change(order, { "colour" => "red" }, expected_coins: 55)
    assert_equal 55, order.coins
  end

  test "17: a stale revision with a different request is refused; a stale revision asking for what is already held is a no-op" do
    order = place
    change(order, { "colour" => "red" })

    assert_raises(Shop::OptionsChanged) { change(order, { "colour" => "black" }, revision: 0) }
    assert_raises(Shop::OptionsChanged) { change(order, { "colour" => "black" }, revision: "nonsense") }
    assert_predicate change(order, { "colour" => "red" }, revision: 0), :unchanged?
    assert_equal 1, order.reload.options_revision
    assert_invariants order
  end

  test "18: a required group the order holds a pick in cannot be cleared" do
    @shop.size.update!(required: true)
    order = place
    error = assert_raises(Shop::OptionRequired) { change(order, { "size" => "" }) }
    assert_match(/Choose Size/, error.message)
    assert_equal 0, order.reload.options_revision
  end

  test "19: a pick that was archived since can be kept, but not swapped for a different archived one" do
    order = place({ "colour" => "red", "size" => "m" })
    make_option!(@shop.colour, key: "blue", position: 2) # the group stays offered while Red and Black are archived
    @shop.red.update!(active: false)
    @shop.black.update!(active: false)

    assert_predicate change(order, { "colour" => "red", "size" => "m" }), :unchanged?
    result = change(order, { "colour" => "red", "size" => "l" })
    assert_equal 65, order.coins
    assert_predicate result, :changed?
    assert_raises(Shop::OptionUnavailable) { change(order, { "colour" => "black" }) }
    assert_invariants order
  end

  test "20: with the flag off nothing can be changed" do
    order = place
    Flipper.disable(:shop_options)
    assert_raises(Orders::NotAllowed) { change(order, { "colour" => "red" }) }
  end

  test "21: the free sticker has nothing to change" do
    sticker = Shop::ClaimSticker.call(user: unlock_sticker!(@buyer))
    assert_raises(Orders::NotAllowed) { change(sticker, {}) }
    assert_raises(Orders::NotAllowed) { staff_change(sticker, { "colour" => "red" }) }
  end

  # ---- who ----

  test "someone else's order and a non-admin acting as staff are refused" do
    order = place
    assert_raises(Orders::NotAllowed) { change(order, { "colour" => "red" }, by: @other, as: :buyer) }
    assert_raises(Orders::NotAllowed) { change(order, { "colour" => "red" }, by: @other, as: :staff, confirm_extra: true) }
    assert_raises(Orders::NotAllowed) { change(order, { "colour" => "red" }, by: nil) }
    assert_equal 0, order.reload.options_revision
  end

  test "an admin who bought the order is acting as its buyer when they say so, and is not audited as staff" do
    @staff.update_columns(verification_status: "verified")
    give_coins(@staff, 100)
    order = place(user: @staff)
    result = change(order, { "colour" => "red" }, by: @staff, as: :buyer)
    assert_equal [ "buyer", nil ], [ result.event.actor_kind, result.event.actor_id ]
    assert_equal 0, AdminAuditEvent.where(action: "order_options_changed").count
  end

  # ---- the rest of the rules ----

  test "clearing an optional group stamps its row and writes none; a later pick writes a new one" do
    order = place
    change(order, { "colour" => "" })
    assert_equal [ [ "size", "m" ] ], order.current_signature
    assert_equal [ [ 0, 1 ] ], order.option_selections.where(group_key: "colour").pluck(:revision, :superseded_at_revision)
    assert_equal [ [ "colour", "black" ], [ "size", "m" ] ], order.original_signature

    change(order, { "colour" => "red" })
    assert_equal [ [ "colour", "red" ], [ "size", "m" ] ], order.current_signature
    assert_equal [ [ 0, 1 ], [ 2, nil ] ], order.option_selections.where(group_key: "colour").order(:revision).pluck(:revision, :superseded_at_revision)
    assert_invariants order
  end

  test "a group left out of the request stays as it is, so a stale form cannot clear a pick" do
    order = place({ "colour" => "red", "size" => "l" })
    change(order, { "size" => "s" })
    assert_equal [ [ "colour", "red" ], [ "size", "s" ] ], order.current_signature
  end

  test "a change to a group staff archived or an option that does not exist is refused" do
    order = place
    assert_raises(Shop::OptionUnknown) { change(order, { "colour" => "green" }) }
    assert_raises(Shop::OptionGroupUnknown) { change(order, { "material" => "cotton" }) }
    @shop.size.update!(active: false)
    assert_raises(Shop::OptionGroupUnknown) { change(order, { "size" => "l" }) }
    assert_predicate change(order, { "colour" => "black" }), :unchanged?, "the archived group's pick is left as it is"
    assert_equal 0, order.reload.options_revision
  end

  test "a malformed request is refused before anything is read" do
    order = place
    assert_raises(Shop::OptionsMalformed) { change(order, { "colour" => [ "red" ] }) }
    assert_raises(Shop::OptionsMalformed) { change(order, "red") }
  end

  test "an order whose item is no longer in the catalogue at all cannot be changed" do
    order = place
    order.update_columns(prize_key: "gone_item")
    assert_raises(Orders::NotAllowed) { change(order, { "colour" => "red" }) }
  end

  test "the staff note is staff only, bounded and free of control characters" do
    order = place
    long = "x" * (Orders::Config.current.note_max + 1)
    assert_raises(Orders::Invalid) { staff_change(order, { "colour" => "red" }, confirm_extra: true, note: long) }
    assert_raises(Orders::Invalid) { staff_change(order, { "colour" => "red" }, confirm_extra: true, note: "bad\u0007note") }
    assert_equal 0, order.reload.options_revision

    result = change(order, { "colour" => "red" }, note: "ignored for a buyer")
    assert_nil result.event.note
  end

  test "the audit trail never holds a label or a note, even a hostile one" do
    @shop.red.update!(label: "Pat Teen <b>", coins_delta: 5)
    order = place({ "colour" => "red" })
    staff_change(order, { "colour" => "black" }, note: "Pat's mum rang")
    audit = AdminAuditEvent.where(action: "order_options_changed").sole
    assert_no_match(/Pat|rang/, audit.metadata.to_json)
  end

  test "renaming and re-pricing labels afterwards never changes what an order holds" do
    order = place({ "colour" => "red", "size" => "l" })
    @shop.red.update!(label: "Crimson", coins_delta: 20)
    @shop.colour.update!(label: "Shade")
    @shop.large.update!(active: false)

    order = Order.find(order.id)
    assert_equal "Colour: Red; Size: L", order.options_labeled
    assert_equal [ 5, 10 ], order.option_lines.map(&:coins_delta)
    assert_equal 65, order.coins
  end

  test "analytics: one event per change with the actor kind and direction, never the choice, and none for a no-op" do
    order = place
    change(order, { "colour" => "red" })
    change(order, { "colour" => "red" })
    staff_change(order, { "colour" => "red", "size" => "s" })
    staff_change(order, { "colour" => "black" })

    events = AnalyticsEvent.where(name: "order_options_changed").order(:id).pluck(:props)
    assert_equal [ { "actor_kind" => "buyer", "direction" => "up" }, { "actor_kind" => "staff", "direction" => "down" } ], events.first(1) + events.last(1)
    assert_equal 3, events.size
    assert_no_match(/red|black/i, events.to_json)
  end

  test "analytics: a change that costs the same is direction same" do
    order = place
    change(order, { "size" => "s" })
    assert_equal "same", AnalyticsEvent.where(name: "order_options_changed").last.props["direction"]
    assert_equal 1, ledger_for(order).count, "no ledger row when the price did not move"
  end

  private

  def order_with_choices_in(status)
    order = place
    case status
    when "shipped" then staff_do("Ship", order, tracking: { carrier: "ups", number: "1Z999AA10123456784" })
    when "fulfilled" then staff_do("Fulfil", order)
    when "cancelled" then staff_do("Cancel", order, reason_code: "buyer_request")
    when "refunded"
      staff_do("Ship", order)
      staff_do("Refund", order, reason_code: "other")
    end
    order.reload
  end
end
