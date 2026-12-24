require "test_helper"

class OrderStatusHelperTest < ActionView::TestCase
  include ShopHelper

  def event(action, **attributes) = OrderEvent.new({ action: action, actor_kind: "buyer" }.merge(attributes))

  test "the plain status events keep their words" do
    assert_equal "Shipped", order_event_text(event("shipped", actor_kind: "staff"))
    assert_equal "Canceled", order_event_text(event("cancelled"))
  end

  test "a change of choices by the buyer says so, with what it did to the price" do
    assert_equal "Options changed (+5 coins)", order_event_text(event("options_changed", options_revision: 1, coins_change: 5))
    assert_equal "Options changed (10 coins back)", order_event_text(event("options_changed", options_revision: 2, coins_change: -10))
    assert_equal "Options changed (1 coin back)", order_event_text(event("options_changed", options_revision: 2, coins_change: -1))
    assert_equal "Options changed", order_event_text(event("options_changed", options_revision: 3, coins_change: 0))
  end

  test "a change by the team says by the team and never carries the staff note" do
    staff = event("options_changed", actor_kind: "staff", options_revision: 1, coins_change: 15, note: "do not show this")
    assert_equal "Options changed by the team (+15 coins)", order_event_text(staff)
    assert_equal "Options changed by the team", order_event_text(event("options_changed", actor_kind: "staff", options_revision: 1, coins_change: 0))
  end

  test "an event the buyer is never shown still has no word: the list of buyer events is what keeps it out" do
    assert_includes OrderEvent::BUYER_ACTIONS, "options_changed"
    assert_raises(KeyError) { order_event_text(event("held", actor_kind: "staff")) }
  end

  # A waiting order says when prizes go out; a sticker, which goes by letter and may leave sooner, does not (the owner, 2026-12-24).
  def explanation(kind) = order_status_explanation(Order.new(kind: kind, status: "requested", coins: 0))

  test "a bought prize waits for the end of Battletown, a sticker does not say so" do
    assert_equal "The team has your order. Prizes are sent out at the end of Battletown.", explanation("purchase")
    assert_equal "The team has your order.", explanation("signup_sticker")
    assert_equal "The team has your order.", explanation("event_sticker")
  end
end
