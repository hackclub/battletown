require "test_helper"
require_relative "../../support/shop_helper"
require_relative "../../support/shop_options_helper"

# Buying with choices (plans/shop-options.md, 11.2): one total charged once, strict resolution, the order's own copy of what was chosen, and a
# replay that still finds its order.
class Shop::PurchaseOptionsTest < ActiveSupport::TestCase
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    @user = verified!(build_user)
    give_coins(@user, 500)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
  end

  def purchase(key = "k#{SecureRandom.hex(4)}", options: {}, **rest) = Shop::Purchase.call(user: @user, prize_key: "tshirt", idempotency_key: key, options: options, **rest)

  def assert_nothing_written(coins = 500)
    assert_equal 0, Order.where(user_id: @user.id).count
    assert_equal 0, OrderOptionSelection.count
    assert_equal coins, Coins::Balance.total(@user)
  end

  test "an item with groups, all optional, bought with no picks: no rows, base_coins equals coins, one debit" do
    order = purchase

    assert_equal [ 50, 50, 0 ], [ order.coins, order.base_coins, order.options_revision ]
    assert_empty order.option_selections
    assert_equal [ -50 ], CoinTransaction.where(user: @user, kind: "purchase").pluck(:amount)
  end

  test "two picks make the total the base plus both deltas, charged once, with the order's own copy of each" do
    order = purchase(options: { "colour" => "red", "size" => "l" })

    assert_equal [ 65, 50 ], [ order.coins, order.base_coins ]
    assert_equal [ -65 ], CoinTransaction.where(user: @user, kind: "purchase").pluck(:amount)
    assert_equal 435, Coins::Balance.total(@user)
    rows = order.current_option_selections.to_a
    assert_equal [ %w[colour Colour red Red 5], %w[size Size l L 10] ], rows.map { |row| [ row.group_key, row.group_label, row.option_key, row.option_label, row.coins_delta.to_s ] }
    assert_equal [ 0, 0 ], rows.map(&:revision)
    assert_equal "Red / L", order.options_text
    assert_equal "Colour: Red; Size: L", order.options_labeled
    assert_equal "8BitDo Pro 2", order.prize_name, "the name is never appended to"
    assert_equal 15, order.options_total
  end

  test "a zero-cost choice is recorded and costs nothing extra" do
    order = purchase(options: { "colour" => "black" })
    assert_equal 50, order.coins
    assert_equal "Black", order.options_text
  end

  test "expected_coins is the total: equal places it, the base while the total is higher is refused, nil skips the check" do
    assert_equal 65, purchase(options: { "colour" => "red", "size" => "l" }, expected_coins: 65).coins
    assert_raises(Shop::PriceChanged) { purchase("k2", options: { "colour" => "red" }, expected_coins: 50) }
    assert_equal 1, Order.where(user_id: @user.id).count
    assert_equal 55, purchase("k3", options: { "colour" => "red" }).coins
  end

  test "staff raising an option's price between the page and the submit is refused, and nothing is written" do
    @shop.red.update!(coins_delta: 9)
    assert_raises(Shop::PriceChanged) { purchase(options: { "colour" => "red" }, expected_coins: 55) }
    assert_nothing_written
  end

  test "staff archiving the picked option between the page and the submit is refused" do
    @shop.red.update!(active: false)
    error = assert_raises(Shop::OptionUnavailable) { purchase(options: { "colour" => "red" }, expected_coins: 55) }
    assert_match(/Red isn't available/, error.message)
    assert_nothing_written
  end

  test "every kind of bad pick is refused with nothing written: no order, no ledger row, no selection" do
    @shop.size.update!(required: true)
    {
      { "size" => "m", "material" => "cotton" } => Shop::OptionGroupUnknown,
      { "size" => "xl" } => Shop::OptionUnknown,
      { "colour" => "red" } => Shop::OptionRequired
    }.each do |picks, error|
      assert_raises(error, picks.inspect) { purchase(options: picks) }
      assert_nothing_written
    end
    assert_raises(Shop::OptionsMalformed) { purchase(options: { "size" => [ "m" ] }) }
    assert_nothing_written
  end

  test "a raw request parameter object is parsed, not trusted" do
    raw = ActionController::Parameters.new(options: { colour: "red" })[:options]
    assert_equal 55, purchase(options: raw).coins
    assert_raises(Shop::OptionsMalformed) { purchase(options: ActionController::Parameters.new(options: { colour: [ "red" ] })[:options]) }
  end

  test "not enough coins for the total, though enough for the base: refused, nothing written" do
    CoinTransaction.where(user: @user).delete_all
    give_coins(@user, 60)
    assert_raises(Shop::InsufficientCoins) { purchase(options: { "colour" => "red", "size" => "l" }) }
    assert_nothing_written(60)
    assert_equal 50, purchase.coins
  end

  test "an unverified buyer cannot buy options either" do
    @user.update_columns(verification_status: "needs_submission")
    assert_raises(Shop::NotVerified) { purchase(options: { "colour" => "red" }) }
    assert_nothing_written
  end

  test "the free sticker is refused before any option is read, and a sticker order has no choices" do
    assert_raises(Shop::FreeItem) { Shop::Purchase.call(user: @user, prize_key: "signup_sticker", idempotency_key: "f1", options: { "colour" => "red" }) }
    sticker = Shop::ClaimSticker.call(user: unlock_sticker!(@user))
    assert_equal 0, sticker.coins
    assert_equal 0, sticker.option_selections.count
    assert_nil sticker.options_text
  end

  test "an item with no groups ignores an empty options hash and refuses a real pick" do
    order = Shop::Purchase.call(user: @user, prize_key: "enamel_pin", idempotency_key: "p1", options: {})
    assert_empty order.option_selections
    assert_raises(Shop::OptionGroupUnknown) { Shop::Purchase.call(user: @user, prize_key: "enamel_pin", idempotency_key: "p2", options: { "colour" => "red" }) }
  end

  test "with the flag off picks are refused and a required group blocks nothing" do
    Flipper.disable(:shop_options)
    @shop.colour.update!(required: true)
    assert_raises(Shop::OptionGroupUnknown) { purchase(options: { "colour" => "red" }) }
    order = purchase
    assert_equal 50, order.coins
    assert_empty order.option_selections
  end

  # ---- replay ----

  test "the same key and the same picks twice: one order, one debit, the same order back" do
    first = purchase("same", options: { "colour" => "red" })
    again = purchase("same", options: { "colour" => "red" })

    assert_equal first, again
    assert_equal 1, Order.where(user_id: @user.id).count
    assert_equal 1, CoinTransaction.where(user: @user, kind: "purchase").count
    assert_equal 445, Coins::Balance.total(@user)
  end

  test "the same key with a different pick, or with the picks left out, is a conflict" do
    purchase("same", options: { "colour" => "red" })
    assert_raises(Shop::KeyConflict) { purchase("same", options: { "colour" => "black" }) }
    assert_raises(Shop::KeyConflict) { purchase("same") }
    assert_raises(Shop::KeyConflict) { purchase("same", options: { "colour" => "red", "size" => "m" }) }
  end

  test "an empty value is the same as no pick when comparing a replay" do
    first = purchase("same", options: { "colour" => "red" })
    assert_equal first, purchase("same", options: { "colour" => "red", "size" => "" })
  end

  test "a replay after the option was renamed, archived or re-priced still returns the order, and charges nothing" do
    first = purchase("same", options: { "colour" => "red" })
    @shop.red.update!(label: "Crimson", coins_delta: 40)
    @shop.red.update!(active: false)

    assert_equal first, purchase("same", options: { "colour" => "red" }, expected_coins: 1)
    assert_equal 445, Coins::Balance.total(@user)
  end

  test "a replay after the order's choices were changed still matches what was originally ordered" do
    first = purchase("same", options: { "colour" => "red" })
    Orders::ChangeOptions.call(order: first, by: @user, as: :buyer, options: { "colour" => "black" }, expected_revision: 0)

    assert_equal first, purchase("same", options: { "colour" => "red" })
    assert_raises(Shop::KeyConflict) { purchase("same", options: { "colour" => "black" }) }
  end

  test "Orders::Place passes the choices through, and the cap is decided before they are looked at" do
    order = Orders::Place.call(user: @user, prize_key: "tshirt", idempotency_key: "pl1", options: { "colour" => "red" })
    assert_equal [ 55, "Red" ], [ order.coins, order.options_text ]

    with_orders_cap(1) do
      assert_raises(Orders::TooManyOpen) { Orders::Place.call(user: @user, prize_key: "tshirt", idempotency_key: "pl2", options: { "colour" => "nonsense" }) }
    end
  end

  test "a refusal over choices is counted as one reason, never with the choice" do
    assert_raises(Shop::OptionUnknown) { Orders::Place.call(user: @user, prize_key: "tshirt", idempotency_key: "pl3", options: { "colour" => "probe" }) }
    event = AnalyticsEvent.where(name: "purchase_refused").order(:id).last
    assert_equal({ "reason" => "options", "item_key" => "tshirt" }, event.props)
  end

  private

  def with_orders_cap(cap)
    original = Orders::Config.current
    Orders::Config.instance_variable_set(:@current, original.with(max_open_requested: cap))
    yield
  ensure
    Orders::Config.instance_variable_set(:@current, original)
  end
end
