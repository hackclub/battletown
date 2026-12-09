require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/orders_helper"
require_relative "../support/shop_options_helper"

# What the request log may hold about the choices a player makes (colour, size): they are what the person ordered, the same class of data as `prize_key`,
# which config/initializers/filter_parameter_logging.rb already keeps out of every request log. The staff option editor's labels go the same way.
class ShopOptionsLoggingTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include OrdersTestHelper
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 600)
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
  end

  teardown { teardown_orders_world }

  def filtered(params) = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters).filter(params)

  test "the parameter filter hides the choices a player sends, as it hides the item they order" do
    result = filtered({ "prize_key" => "tshirt", "options" => { "colour" => "red", "size" => "xl" } })
    assert_equal ActiveSupport::ParameterFilter::FILTERED, result["prize_key"]
    assert_equal ActiveSupport::ParameterFilter::FILTERED, result["options"], "options (colour, size) are what the person ordered and must not reach the request log"
    # A request line is filtered before it is parsed: its keys are the raw query string's.
    assert_equal ActiveSupport::ParameterFilter::FILTERED, filtered({ "options%5Bsize%5D" => "m" })["options%5Bsize%5D"]
    assert_equal ActiveSupport::ParameterFilter::FILTERED, filtered({ "options[size]" => "m" })["options[size]"]
    assert_equal "m", filtered({ "options_other" => "m" })["options_other"]
    assert_equal ActiveSupport::ParameterFilter::FILTERED, filtered({ "prize_options" => { "amount" => "usd_100" } })["prize_options"], "a goal's choices (a SQL bind value) too"
  end

  test "the parameter filter hides the words of the order's own copy of a choice and the option editor's forms, and nothing nearby" do
    result = filtered({ "option_label" => "Red", "group_label" => "Colour", "shop_option" => { "label" => "Red", "key" => "red" },
                       "shop_option_group" => { "label" => "Colour" }, "shop_item_options" => "kept", "option_count" => "3" })
    %w[option_label group_label shop_option shop_option_group].each do |name|
      assert_equal ActiveSupport::ParameterFilter::FILTERED, result[name], "#{name} should be filtered"
    end
    assert_equal "kept", result["shop_item_options"], "only the exact names are hidden, not everything that mentions options"
    assert_equal "3", result["option_count"]
  end

  # A redirect's address is logged as "Redirected to ..." with no parameter filter, so the picks must not be in it: they wait in the session instead
  # (PickedOptions). The request line of the page that reads them has none either.
  def log_of
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    ActionController::Base.logger = Rails.logger
    yield
    io.string
  ensure
    Rails.logger = original
    ActionController::Base.logger = original
  end

  def assert_no_picks_in(log, where)
    assert_match(/Redirected to /, log, where)
    assert_no_match(/options%5B|options\[|colour|size=|=red|=xl/, log, "#{where}: the choices are in the log")
  end

  test "a refused order sends the buyer back to the item page without the choices in the redirect, and the page that reads them logs none either" do
    sign_in_as @buyer
    key = SecureRandom.hex(16)
    log = log_of { post orders_path, params: { prize_key: "tshirt", idempotency_key: key, options: { colour: "red", size: "xl" }, expected_coins: "1" } }
    assert_no_picks_in log, "the refusal"
    assert_redirected_to shop_item_path("tshirt", draft: key)

    log = log_of { follow_redirect! }
    assert_response :success
    assert_includes log, 'Started GET "/shop/items/tshirt'
    assert_no_match(/options|colour|=red/, log)
    assert_select "input#shop-option-colour-red[checked]"
  end

  test "a refused change of an order's choices sends the buyer back without the choices in the redirect" do
    order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: "k#{SecureRandom.hex(6)}", options: { "colour" => "black", "size" => "m" })
    sign_in_as @buyer
    log = log_of { patch update_options_order_path(order), params: { options: { colour: "red", size: "l" }, expected_revision: "0", expected_coins: "1" } }
    assert_no_picks_in log, "the refused change"
    assert_redirected_to options_order_path(order)
  end
end
