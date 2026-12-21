require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

# Owner decision 4: everything that shows or compares a price on an item keeps using the BASE price, however dear its options are (plans/shop-options.md,
# 6.1 and 11.9). The landing page and the onboarding prize picker must come out byte for byte the same with a +10 option on the item as without; the
# shop grid keeps the base price too, and only adds the words "from".
#
# Changed on purpose (the owner, 2026-12-09, goals with a choice): the dashboard follows the goal as the player aimed at it (User#goal). It is still byte
# for byte the same while the goal holds no pick and nothing is required, but a goal that picked the +10 choice shows that price, name and progress.
class ShopOptionsUntouchedPagesTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    verified!(@user)
    give_coins(@user, 20)
    @user.update_columns(prize_key: "tshirt")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  # The page with what changes on every request (CSRF tokens, the CSP nonce) taken out.
  def page(path)
    get path
    assert_response :success
    response.body.gsub(/(authenticity_token|csrf-token|csp-nonce)([^>]*?)(value|content)="[^"]*"/, '\1\2\3="X"').gsub(/nonce="[^"]*"/, 'nonce="X"')
  end

  def with_options(flag)
    make_options_shop!("tshirt")
    flag ? Flipper.enable(:shop_options) : Flipper.disable(:shop_options)
    yield
  ensure
    Flipper.disable(:shop_options)
    delete_shop_options!
  end

  test "the landing page is identical with an expensive option on the item, with the flag on or off" do
    before = page("/")
    [ false, true ].each do |flag|
      with_options(flag) { assert_equal before, page("/"), "the landing page changed with the shop_options flag #{flag ? 'on' : 'off'}" }
    end
  end

  test "the dashboard prize panel is identical with an expensive option on the item while the goal picks none, with the flag on or off" do
    sign_in_as @user
    before = page(dashboard_path)
    assert_includes before, "50 coins", "the panel names the base price"
    [ false, true ].each do |flag|
      with_options(flag) { assert_equal before, page(dashboard_path), "the dashboard changed with the shop_options flag #{flag ? 'on' : 'off'}" }
    end
  end

  test "the dashboard follows a goal that picked the expensive option, and falls back to the base the moment the flag is off" do
    sign_in_as @user
    before = page(dashboard_path)
    with_options(true) do
      @user.update!(prize_options: { "size" => "l" })
      after = page(dashboard_path)
      assert_not_equal before, after
      assert_includes after, "8BitDo Pro 2 (L)"
      assert_select "dialog#shop-item-tshirt-dialog progress[max='60']"
      Flipper.disable(:shop_options)
      assert_equal before, page(dashboard_path), "with the flag off the goal is the item as it is"
    end
  end

  test "the onboarding prize picker is identical with an expensive option on the item" do
    sign_in_as users(:new_user)
    patch onboarding_step_path("age"), params: { user: { age_group: "teen" } }
    before = page(onboarding_step_path("prize"))
    with_options(true) { assert_equal before, page(onboarding_step_path("prize")) }
  end

  test "the shop grid keeps the base price and only adds the word from; nothing else on the grid changes price" do
    sign_in_as @user
    get shop_path
    assert_select ".shelf-item .item-tag__from", count: 0
    with_options(true) do
      get shop_path
      prices = css_select(".shelf-item").to_h { |tile| [ tile.at_css(".item-tag__name").text, tile.at_css(".item-tag__price").text.squish ] }
      tshirt = Prize.find("tshirt")
      assert_equal "from #{tshirt.coins} coins", prices.fetch(tshirt.name)
      assert_equal 50, tshirt.coins, "the item's own price is still the base price"
      assert_equal 1, prices.values.count { |text| text.start_with?("from ") }, "only the item that has a dearer choice says from"
    end
  end
end
