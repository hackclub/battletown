require "application_system_test_case"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

# The choices on the item page in a real browser: keyboard only, the live total and the button following the radios, a shortage that stops the
# button, and a 390px phone with no sideways scroll and 44px rows (plans/shop-options.md, 8 and 11.8).
class ShopOptionsSystemTest < ApplicationSystemTestCase
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    @user = users(:onboarded)
    verified!(@user)
    @user.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4)
    give_coins(@user, 500)
    @shop = make_options_shop!
    ShopItem.find_by!(key: "tshirt").update!(requires_shipping: false) # a button that is on without an address, so the label and the guard can be seen
    Flipper.enable(:shop_options)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit dashboard_path
    click_button "Sign in"
    assert_no_button "Sign in", wait: 10 # signed in before the next visit: the click's navigation is not waited for
    visit shop_item_path("tshirt")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def total_text = find("#option-total").text

  def expected_coins = find("input[name=expected_coins]", visible: :all).value

  test "the total, the price, the hidden expected total and the button follow the picks" do
    assert_equal "Total 50 coins", total_text
    assert_selector "#confirm-price", text: "from 50 coins"

    choose "Red, +5 coins", allow_label_click: true
    choose "L, +10 coins", allow_label_click: true
    assert_equal "Total 65 coins", total_text
    assert_selector "#confirm-price", text: "65 coins"
    assert_no_selector "#confirm-price", text: "from"
    assert_equal "65", expected_coins
    assert_button "Place order for 65 coins"
    assert_selector "#confirm-after", text: "435 coins"

    choose "No choice", match: :first, allow_label_click: true
    assert_equal "Total 60 coins", total_text
    assert_equal "60", expected_coins
  end

  test "a keyboard alone can pick, change and take a pick back, and the new total is in the live region" do
    find("#shop-option-colour-none").click
    assert_equal "Total 50 coins", total_text
    find("#shop-option-colour-none").send_keys(:arrow_down, :arrow_down) # Black, then Red
    assert_equal "Total 55 coins", total_text
    assert find("#shop-option-colour-red").checked?
    find("#shop-option-colour-red").send_keys(:arrow_up, :arrow_up) # back to No choice: a normal radio move, never click-again
    assert find("#shop-option-colour-none").checked?
    assert_equal "Total 50 coins", total_text
    assert_equal "polite", find("#option-total").find(:xpath, "..")["aria-live"]
  end

  test "when the total is more than the coins the button says so and does not send" do
    CoinTransaction.where(user_id: @user.id).delete_all
    give_coins(@user, 52)
    visit shop_item_path("tshirt")
    assert_no_selector "#option-short", text: /need/
    choose "Red, +5 coins", allow_label_click: true
    assert_selector "#option-short", text: "You need 3 coins more"
    assert_selector "#confirm-after", text: "Short by 3 coins"
    assert_selector "button[aria-disabled=true]", text: "Place order for 55 coins"
    click_button "Place order for 55 coins"
    assert_current_path shop_item_path("tshirt")
    assert_equal 0, Order.where(user_id: @user.id).count
    choose "No choice", match: :first, allow_label_click: true
    assert_no_selector "button[aria-disabled=true]"
  end

  test "placing the order from the page charges the total and keeps the picks" do
    choose "Red, +5 coins", allow_label_click: true
    click_button "Place order for 55 coins"
    assert_text "Order placed"
    assert_text "Colour: Red"
    assert_equal 445, Coins::Balance.total(@user)
  end

  test "on a 390px phone there is no sideways scroll and every choice row is a 44px target" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit shop_item_path("tshirt")
    assert_selector ".shop-options__choice"
    overflow = page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
    assert_operator overflow, :<=, 0
    heights = page.evaluate_script("[...document.querySelectorAll('.shop-options__choice')].map((row) => row.getBoundingClientRect().height)")
    assert heights.all? { |height| height >= 43.5 }, "rows are at least 44px tall: #{heights.inspect}"
  end
end
