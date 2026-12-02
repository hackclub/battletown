require "application_system_test_case"
require_relative "../support/shop_helper"

# Hold to redeem in the item pop-up, in a real browser: a full hold orders, an early release orders nothing, a posted item waits for its address
# and falls back to the order page with none. Real pointer and key presses (Selenium actions), with the charge time shortened through the controller's value.
class HoldRedeemSystemTest < ApplicationSystemTestCase
  include ShopTestHelper

  setup do
    @user = users(:onboarded)
    verified!(@user)
    @user.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4)
    give_coins(@user, 500)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit dashboard_path
    click_button "Sign in"
    assert_no_button "Sign in", wait: 10
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def digital!
    ShopItem.find_by!(key: "tshirt").update!(requires_shipping: false)
    Prize.reload!
  end

  def open_popup
    find("a.shelf-item__open[data-shop-item-dialog-param='shop-item-tshirt-dialog']").click
    assert_selector "dialog[open] .redeem__button"
  end

  def tune(duration:, boom_delay: 80)
    page.execute_script("const r = document.querySelector('dialog[open] .redeem'); r.dataset.holdRedeemDurationValue = '#{duration}'; r.dataset.holdRedeemBoomDelayValue = '#{boom_delay}'")
  end

  def hold(seconds)
    button = find("dialog[open] .redeem__button")
    page.driver.browser.action.move_to(button.native).click_and_hold.pause(duration: seconds).release.perform
  end

  test "holding the button to full charge places the order and shows the order page" do
    digital!
    visit shop_path
    open_popup
    tune(duration: 300)
    assert_difference -> { @user.orders.count }, 1 do
      hold(1.0)
      assert_text "Order placed", wait: 10
    end
    assert_current_path %r{\A/shop/orders/\d+}
  end

  test "letting go early orders nothing and the charge drains back" do
    digital!
    visit shop_path
    open_popup
    tune(duration: 5000)
    hold(0.5)
    assert_selector "dialog[open] .redeem__button[style*='--hold: 0;']", wait: 5
    sleep 0.5
    assert_equal 0, @user.orders.count
    assert_current_path shop_path
  end

  test "a plain click does not order, and holding Space does" do
    digital!
    visit shop_path
    open_popup
    tune(duration: 300)
    find("dialog[open] .redeem__button").click
    sleep 1
    assert_equal 0, @user.orders.count
    key = ->(type) { page.execute_script("document.querySelector('dialog[open] .redeem__button')?.dispatchEvent(new KeyboardEvent('#{type}', { key: ' ', bubbles: true, cancelable: true }))") }
    key.call(:keydown) # held until it goes off, as Space is, and the page leaves before a keyup
    sleep 1
    assert_text "Order placed", wait: 10
    assert_equal 1, @user.orders.count
  end

  test "a posted item preselects the first address and sends it with the order" do
    visit shop_path
    key = find("#shop-redeem-tshirt input[name=idempotency_key]", visible: :all).value
    offer_addresses!(@user, key)
    open_popup
    assert_selector "dialog[open] select[name=address_id] option[selected]", visible: :all, wait: 10
    assert_no_selector "dialog[open] .redeem__button[disabled]"
    tune(duration: 300)
    hold(1.0)
    assert_text "Order placed", wait: 10
    assert_equal "One Example Street", @user.orders.last.address.line_1
  end

  test "a posted item with no address becomes a link to the order page" do
    visit shop_path
    open_popup
    assert_selector "dialog[open] #address-reauth", wait: 10
    assert_no_selector "dialog[open] .redeem__button[disabled]"
    find("dialog[open] .redeem__button").click
    assert_current_path shop_item_path("tshirt")
    assert_equal 0, @user.orders.count
  end
end
