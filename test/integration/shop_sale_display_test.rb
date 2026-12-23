require "test_helper"
require_relative "../support/shop_helper"

# What a player sees of the sale: in the Armoury a banner and the old price struck through (and said in words; the landing page shows only the sale hours) until the sale ends at 23:59 Eastern on
# December 31 (config/shop_sale.yml), the Armoury's line saying when; after that neither, and the prices stay where the sale put them.
class ShopSaleDisplayTest < ActionDispatch::IntegrationTest
  include ShopTestHelper

  def helper_hours_short(text) = ApplicationController.helpers.hours_short(text)
  def helper_hours_number(text) = ApplicationController.helpers.hours_number(text)

  setup do
    OmniAuth.config.test_mode = true
    @user = eligible!(users(:onboarded))
    give_coins(@user, 500)
    ShopItem.find_by!(key: "tshirt").update!(coins: 30, was_coins: 50)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    travel_back
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "the sale ends at 23:59 Eastern on December 31" do
    assert_equal Time.utc(2027, 1, 1, 4, 59, 59), ShopItems::Sale.ends_at
  end

  test "during the sale: the tag, the old price struck through and in words, and when it ends" do
    travel_to Time.utc(2026, 12, 20, 12)
    get shop_path
    assert_select "[data-testid=shop-sale-note]", /Lower prices until December 31\./
    assert_select ".sale-tag", 0, "the banner says there is a sale: no pill on every item"
    assert_select ".shelf-item s.sale-was", text: "50"
    assert_select ".shelf-item .visually-hidden", text: /was/
    get shop_item_path("tshirt")
    assert_select "#confirm-price s.sale-was", text: "50 coins"
  end

  test "during the sale each hero prize's tag carries its percent off, sale hours and old hours, and no prize grid is left" do
    travel_to Time.utc(2026, 12, 20, 12)
    delete "/logout"
    bytes = File.binread(Rails.root.join("app/assets/images/landing/backdrop/hill-a-1920.webp"))
    ShopItem.create!(key: "bambu_a1_mini", name: "Printer", description: "", coins: 50, was_coins: 120, tier: "shop", kind: "regular", position: 990, image_content: bytes,
                     image_byte_size: bytes.bytesize, image_width: 1920, image_height: 1235, image_sha256: Digest::SHA256.hexdigest(bytes))
    prize = Prize.find("bambu_a1_mini")
    assert prize.on_sale?
    get "/?hero=current"
    assert_select ".lc-loot .lc-tag .lc-tag__pill strong", text: helper_hours_short(prize.hours_text)
    assert_select ".lc-loot .lc-tag .visually-hidden", text: /was #{Regexp.escape(helper_hours_number(prize.was_hours_text))} hours/
    assert_select ".lc-loot .lc-tag .lc-tag__pill s", text: helper_hours_short(prize.was_hours_text)
    assert_select ".lc-prize, .lc-shelf, .lc-deals", 0
  end

  test "after it ends: no tag, no old price, no line, and the price stays where the sale put it" do
    travel_to Time.utc(2027, 1, 1, 5)
    get shop_path
    assert_select "[data-testid=shop-sale-note]", 0
    assert_select ".sale-tag", 0
    assert_select "s.sale-was", 0
    assert_equal 30, Prize.find("tshirt").coins
    assert_not Prize.find("tshirt").on_sale?
  end

  test "the prize section is headed by the sale line while a sale is live, with the real percent and date, and has none after it ends" do
    travel_to Time.utc(2026, 12, 20, 12)
    delete "/logout"
    bytes = File.binread(Rails.root.join("app/assets/images/landing/backdrop/hill-a-1920.webp"))
    ShopItem.create!(key: "pinecil", name: "Pinecil", description: "", coins: 50, was_coins: 120, tier: "shop", kind: "regular", position: 991, image_content: bytes,
                     image_byte_size: bytes.bytesize, image_width: 1920, image_height: 1235, image_sha256: Digest::SHA256.hexdigest(bytes))
    get "/"
    assert_select ".lc-more [data-testid=landing-sale-head]", text: "Up to 58% off until Battletown ends December 31!!"
    get "/?loot=11"
    assert_response :success
    travel_to Time.utc(2027, 1, 1, 5)
    get "/"
    assert_select "[data-testid=landing-sale-head]", 0
  end
end
