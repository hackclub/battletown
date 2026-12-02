require "test_helper"

# The one event this feature adds (config/analytics.yml): an actor kind and a direction, nothing about the choice, and a refusal reason for choices.
class AnalyticsOrderOptionsEventsTest < ActiveSupport::TestCase
  test "order_options_changed carries only an actor kind and a direction" do
    assert_equal({ "actor_kind" => "buyer", "direction" => "up" }, Analytics::Events.clean(:order_options_changed, actor_kind: "buyer", direction: "up"))
    assert_equal %i[actor_kind direction], Analytics::Events.definitions.fetch(:order_options_changed).keys
    [ { actor_kind: "teen", direction: "up" }, { actor_kind: "buyer", direction: "sideways" }, { actor_kind: "buyer", direction: "up", label: "Red" },
      { actor_kind: "buyer", direction: "up", option_key: "red" } ].each do |bad|
      assert_raises(Analytics::Events::Invalid, bad.inspect) { Analytics::Events.clean(:order_options_changed, bad) }
    end
  end

  test "a purchase can be refused for the reason options, and for nothing free-form" do
    assert_equal({ "reason" => "options", "item_key" => "tshirt" }, Analytics::Events.clean(:purchase_refused, reason: "options", item_key: "tshirt"))
    assert_raises(Analytics::Events::Invalid) { Analytics::Events.clean(:purchase_refused, reason: "Pick a colour", item_key: "tshirt") }
  end

  test "every Shop::OptionsError maps to the reason options, and PriceChanged keeps its old reason" do
    user = User.create!(hca_uid: "ident!opts-#{SecureRandom.hex(4)}")
    [ Shop::OptionsMalformed, Shop::OptionGroupUnknown, Shop::OptionUnknown, Shop::OptionUnavailable, Shop::OptionRequired, Shop::OptionsChanged ].each do |error|
      AnalyticsEvent.delete_all
      Analytics::Product.purchase_refused(user, "tshirt", error.new)
      assert_equal "options", AnalyticsEvent.sole.props["reason"], error.name
    end
    AnalyticsEvent.delete_all
    Analytics::Product.purchase_refused(user, "tshirt", Shop::PriceChanged.new)
    assert_equal "other", AnalyticsEvent.sole.props["reason"]
  end

  test "the event names the buyer's order, once per revision" do
    user = User.create!(hca_uid: "ident!opts-#{SecureRandom.hex(4)}")
    order = Order.create!(user: user, prize_key: "tshirt", prize_name: "8BitDo Pro 2", coins: 55, base_coins: 50, options_revision: 1, kind: "purchase", idempotency_key: "ev1")
    2.times { Analytics::Product.order_options_changed(order, "staff", -5) }
    order.update_columns(options_revision: 2)
    Analytics::Product.order_options_changed(order, "staff", 0)

    assert_equal [ { "actor_kind" => "staff", "direction" => "down" }, { "actor_kind" => "staff", "direction" => "same" } ], AnalyticsEvent.order(:id).map(&:props)
    assert_equal [ user.id ], AnalyticsEvent.distinct.pluck(:user_id)
  end
end
