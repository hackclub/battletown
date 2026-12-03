require "test_helper"
require_relative "../support/shop_helper"

# The free sticker waits for the first 15 counted coded minutes (Shop::StickerUnlock): the claim page and the claim are refused before that,
# on the server, whatever the dashboard shows.
class StickerClaimsTest < ActionDispatch::IntegrationTest
  include ShopTestHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded) # signed up long ago, so any day since counts
    @user.update_columns(signed_up_on: Date.new(2026, 11, 1))
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "the claim page is refused with a friendly message and a redirect to the dashboard before 15 minutes" do
    get new_shop_sticker_path
    assert_redirected_to dashboard_path
    assert_equal "Code for 15 minutes to unlock your free sticker. 15 minutes to go.", flash[:alert]
    follow_redirect!
    assert_select ".flash", text: /Code for 15 minutes to unlock your free sticker\. 15 minutes to go\./
  end

  test "the message counts down: 899 seconds is 1 minute to go" do
    unlock_sticker!(@user, seconds: 899)
    get new_shop_sticker_path
    assert_redirected_to dashboard_path
    assert_equal "Code for 15 minutes to unlock your free sticker. 1 minute to go.", flash[:alert]
  end

  test "the claim page shows no address card before 15 minutes, and its address lookup offers nothing" do
    get new_shop_sticker_path
    assert_select "#sticker-form", 0
    assert_select "turbo-frame", 0
    get shop_addresses_path(purpose: "sticker")
    assert_no_match(/addr_/, response.body)
    assert_nil AddressOffer.live_for(@user, "sticker")
  end

  test "claiming before 15 minutes makes no order and no coins, and goes back to the dashboard" do
    offer_addresses!(@user, "sticker", [ hca_address("addr_stick") ])
    assert_no_difference [ "Order.count", "CoinTransaction.count" ] do
      post shop_sticker_path, params: { address_id: "addr_stick" }
    end
    assert_redirected_to dashboard_path
    assert_match(/Code for 15 minutes to unlock your free sticker/, flash[:alert])
  end

  test "at 900 seconds the page opens, with its address step, and the claim goes through" do
    unlock_sticker!(@user)
    get new_shop_sticker_path
    assert_response :success
    assert_select "form#sticker-form", 1
    assert_select "h1", text: /Claim your free Battletown sticker/
    offer_addresses!(@user, "sticker", [ hca_address("addr_stick") ])
    assert_difference "Order.where(kind: 'signup_sticker').count", 1 do
      post shop_sticker_path, params: { address_id: "addr_stick" }
    end
    assert_redirected_to dashboard_path
    assert_match(/Sticker claimed/, flash[:notice])
    assert_equal 0, Order.find_by!(user: @user, kind: "signup_sticker").coins
  end

  test "time before sign-up does not unlock it" do
    @user.update_columns(signed_up_on: Date.current)
    HourEntry.create!(user: @user, local_date: Date.current - 2, seconds: 3_600, source: "manual", note: "before sign-up", idempotency_key: SecureRandom.hex(6))
    get new_shop_sticker_path
    assert_redirected_to dashboard_path
  end

  test "someone who already claimed is sent to their orders (the pop-up on the dashboard), not told to code more" do
    unlock_sticker!(@user)
    Shop::ClaimSticker.call(user: @user)
    get new_shop_sticker_path
    assert_redirected_to your_orders_path
  end
end
