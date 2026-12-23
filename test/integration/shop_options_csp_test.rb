require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/orders_helper"
require_relative "../support/shop_options_helper"

# The content security policy (style-src 'self' plus a nonce) refuses a style="" attribute and an inline <style> or <script> without the nonce, and the
# browser logs each one. The pages that draw choices and the availability notice must emit none: sizes and colours come from CSS classes, and the one script
# on the page is the importmap's, which carries the nonce.
class ShopOptionsCspTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include OrdersTestHelper
  include ShopOptionsHelper

  setup do
    setup_orders_world(coins: 600)
    [ @buyer, @other ].each { |user| user.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4) }
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
    @order = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: "csp-#{SecureRandom.hex(4)}", options: { "colour" => "red", "size" => "l" })
    sign_in_as @buyer
  end

  teardown { teardown_orders_world }

  def assert_no_inline_style_or_script(path, headers: {})
    get path, headers: headers
    assert_response :success, path
    page = Nokogiri::HTML(response.body)
    assert_empty page.css("[style]").map { |node| node.to_s[0, 80] }, "#{path} has a style attribute"
    assert_empty page.css("style").map { |node| node.to_s[0, 80] }, "#{path} has an inline <style>"
    unsigned = page.css("script:not([src])").reject { |node| node["nonce"].present? }
    assert_empty unsigned.map { |node| node.to_s[0, 80] }, "#{path} has an inline <script> without a nonce"
  end

  test "the item page with choices and the availability notice carries no style attribute and no inline style or unsigned script" do
    post orders_path, params: { prize_key: "tshirt", idempotency_key: SecureRandom.hex(16), options: { colour: "red", size: "m" }, expected_coins: "1" } # a refusal sends the picks back in the session
    follow_redirect!
    assert_select ".shop-options", 1
    assert_select "input#shop-option-colour-red[checked]"
    assert_select "#availability-notice", 1
    assert_select ".shop-options [style], .shop-options-card [style], #availability-notice[style]", 0
    assert_no_inline_style_or_script shop_item_path("tshirt")
  end

  test "the change choices page, the order page, the list and the armoury carry none either" do
    [ options_order_path(@order), order_path(@order), shop_path, dashboard_path ].each { |path| assert_no_inline_style_or_script path }
    assert_no_inline_style_or_script orders_path, headers: OrdersList::FRAME_HEADERS # the list: the orders pop-up's frame
  end

  test "the staff option editor and a queue with choices carry none either" do
    as_admin(@staff)
    [ admin_shop_item_options_path("tshirt"), admin_order_path(@order), admin_orders_path ].each { |path| assert_no_inline_style_or_script path }
  end

  test "no view or helper of the choices writes a style attribute or an inline script" do
    files = Dir[Rails.root.join("app/views/{shop,orders,admin/shop_option_groups}/**/*.erb")] + [ Rails.root.join("app/helpers/shop_helper.rb").to_s ]
    files.each { |file| assert_no_match(/\sstyle[=:]|<style|<script|html_safe/, File.read(file), file) }
  end
end
