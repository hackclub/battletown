require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/ships_test_support"

# What a player sees of the sale: in the Armoury a banner and the old price struck through (and said in words; the landing page shows only the sale
# hours) until 2 days after every ship sent by December 31 is reviewed (config/shop_sale.yml); after that neither, and the prices stay where the sale
# put them. When that end comes is in test/services/shop_items/sale_end_test.rb.
class ShopSaleDisplayTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include ShipsTestSupport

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

  NOW = Time.utc(2026, 12, 20, 12)
  NEW_YEAR = Time.utc(2027, 1, 2, 12) # past December 31, with a ship from then still waiting

  def hold_sale_open!
    user = users(:onboarded)
    project = Project.create!(user: user, name: "Held", kind: "game")
    insert_ship_sql!(raw_ship_values(user, project, submitted_at: "2026-12-30 12:00:00"))
    ShopItems::Sale.reset!
  end

  def pinecil!
    bytes = File.binread(Rails.root.join("app/assets/images/landing/backdrop/hill-a-1920.webp"))
    ShopItem.create!(key: "pinecil", name: "Pinecil", description: "", coins: 50, was_coins: 120, tier: "shop", kind: "regular", position: 991, image_content: bytes,
                     image_byte_size: bytes.bytesize, image_width: 1920, image_height: 1235, image_sha256: Digest::SHA256.hexdigest(bytes))
  end

  test "during the sale: the tag, the old price struck through and in words, and what the end waits for" do
    travel_to NOW
    get shop_path
    assert_select "[data-testid=shop-sale-note]", /Lower prices until 2 days after every ship sent by December 31 is reviewed\./
    assert_select ".sale-tag", 0, "the banner says there is a sale: no pill on every item"
    assert_select ".shelf-item s.sale-was", text: "50"
    assert_select ".shelf-item .visually-hidden", text: /was/
    get shop_item_path("tshirt")
    assert_select "#confirm-price s.sale-was", text: "50 coins"
  end

  test "during the sale each hero prize's tag carries its percent off, sale hours and old hours, and no prize grid is left" do
    travel_to NOW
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

  test "after December 31, while a ship from then waits: tags, old prices and the banner stay" do
    hold_sale_open!
    travel_to NEW_YEAR
    get shop_path
    assert_select "[data-testid=shop-sale-note]", /Lower prices until 2 days after every ship sent by December 31 is reviewed\./
    assert_select ".shelf-item s.sale-was", text: "50"
    assert Prize.find("tshirt").on_sale?
  end

  test "once the end is known the banner names its day" do
    travel_to Time.utc(2027, 1, 1, 12) # no ships at all: it ends 2 days after December 31
    get shop_path
    assert_select "[data-testid=shop-sale-note]", /Lower prices until January 2\./
  end

  test "after it ends: no tag, no old price, no line, and the price stays where the sale put it" do
    travel_to Time.utc(2027, 1, 3, 5)
    get shop_path
    assert_select "[data-testid=shop-sale-note]", 0
    assert_select ".sale-tag", 0
    assert_select "s.sale-was", 0
    assert_equal 30, Prize.find("tshirt").coins
    assert_not Prize.find("tshirt").on_sale?
  end

  test "a fixed end still wins: the banner names it and everything goes after it" do
    with_sale_ending(Time.iso8601("2026-12-24T23:59:59-05:00")) do
      travel_to NOW
      get shop_path
      assert_select "[data-testid=shop-sale-note]", /Lower prices until December 24\./
      travel_to Time.utc(2026, 12, 26)
      get shop_path
      assert_select "[data-testid=shop-sale-note]", 0
      assert_select "s.sale-was", 0
    end
  end

  test "the landing page asks to ship by December 31 for sale prices, and says nothing of it after that day" do
    travel_to NOW
    delete "/logout"
    pinecil!
    get "/"
    assert_select ".lc-more [data-testid=landing-sale-head]", text: "Up to 58% off when you ship by December 31!!"
    assert_select ".lc-dock__label", text: "Ship by Dec 31 for sale prices"
    get "/?loot=11"
    assert_response :success
    hold_sale_open!
    travel_to NEW_YEAR
    get "/"
    assert_select "[data-testid=landing-sale-head]", 0
    assert_select ".lc-dock__label", text: /sale prices/, count: 0
    assert_select ".lc-tag__pill s" # the prizes themselves are still on sale
  end

  test "the docs say when the sale ends, and say none is running once nothing is on sale" do
    travel_to NOW
    get docs_path
    assert_select "#dates ~ p", text: "Ship by December 31. If a ship is sent back for changes, you can still ship it again after that."
    assert_select "#dates ~ p", text: /until 2 days after every ship sent by December 31 has been reviewed, so waiting/
    get docs_section_path("coins")
    assert_select "#sale ~ p", text: /is discounted until 2 days after every ship sent by December 31 has been reviewed/
    ShopItem.update_all(was_coins: nil)
    Prize.reload!
    get docs_section_path("coins")
    assert_select "#sale ~ p", text: /No sale is running right now/
    get docs_path
    assert_select "#dates ~ p", text: /cost fewer coins/, count: 0
  end

  test "the docs render with an empty shop table" do
    ShopOption.delete_all
    ShopOptionGroup.delete_all
    ShopItem.delete_all
    Prize.reload!
    get docs_section_path("coins")
    assert_response :success
    assert_select "#sale ~ p", text: /No sale is running right now/
  end
end
