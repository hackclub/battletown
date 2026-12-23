require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

# The item page with choices (colour, size) and placing the order with them: what the page draws, what it sends, and how a refusal sends the
# buyer back with their picks still made (plans/shop-options.md, 8 and 11). Item "tshirt" costs 50 and ships; Colour Black +0 / Red +5,
# Size S +0 / M +0 / L +10.
class ShopOptionsPurchaseTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    verified!(@user)
    give_coins(@user, 500)
    @shop = make_options_shop!
    sign_in_as @user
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

  def text_of_page = CGI.unescapeHTML(response.body)

  def key_on_page = css_select("form#order-form input[name=idempotency_key]").first["value"]

  # Opens the item page the way a person gets it with picks already made: a refused order (a stale total) sends them back and the picks ride in the
  # session, never in the address (PickedOptions). Returns nothing; the page is the response.
  def get_item_with_picks(picks)
    post_order_as @user, key: SecureRandom.hex(16), options: picks, expected_coins: "1"
    assert_response :redirect
    assert_not_includes response.location, "options", "the picks are not in the address"
    follow_redirect!
    assert_response :success
  end

  # ---- the flag ----

  test "with the flag off the page shows no choices at all, even though the item has groups" do
    get shop_item_path("tshirt")
    assert_response :success
    assert_select ".shop-options", 0
    assert_select "[data-controller~=option-picker]", 0
    assert_select "form#order-form input[name=expected_coins][value='50']"
  end

  # ---- the markup ----

  test "each group is a fieldset with a legend, its radios share one name and every radio has a real label with the price in words" do
    with_feature(:shop_options) do
      get shop_item_path("tshirt")
      assert_response :success

      assert_select "fieldset", 2
      assert_select "fieldset > legend#shop-option-colour-legend", text: /Colour\s*\(optional\)/
      assert_select "fieldset > legend#shop-option-size-legend", text: /Size\s*\(optional\)/
      assert_select "fieldset input[type=radio][name='options[colour]']", 3, "No choice, Black, Red"
      assert_select "fieldset input[type=radio][name='options[size]']", 4, "No choice, S, M, L"
      css_select("input[type=radio][name^='options[']").each do |radio|
        assert_select "label[for='#{radio['id']}']", 1, "radio #{radio['id']} has its label"
      end
      assert_select "label[for=shop-option-colour-red]", text: /Red\s*,\s*\+5 coins/
      assert_select "label[for=shop-option-size-l]", text: /L\s*,\s*\+10 coins/
      assert_select "label[for=shop-option-colour-black]", text: /\ABlack\s*\z/, count: 1
    end
  end

  test "an optional group starts on a real No choice radio, and a required group has none and marks its radios required" do
    with_feature(:shop_options) do
      get shop_item_path("tshirt")
      assert_select "input#shop-option-colour-none[type=radio][value=''][checked]", 1
      assert_select "label[for=shop-option-colour-none]", text: "No choice"

      @shop.colour.update!(required: true)
      get shop_item_path("tshirt")
      assert_select "fieldset > legend#shop-option-colour-legend", text: /\(required\)/
      assert_select "input#shop-option-colour-none", 0
      assert_select "input[name='options[colour]'][required]", 2
      assert_select "input[name='options[colour]'][checked]", 0, "nothing is picked for the buyer"
    end
  end

  test "a group with more than six choices is a labelled dropdown, with a Choose entry when required" do
    group = make_group!("tshirt", key: "model", label: "Model", position: 2, required: true)
    7.times { |i| make_option!(group, key: "m#{i}", label: "Model #{i}", coins_delta: i, position: i) }
    with_feature(:shop_options) do
      get shop_item_path("tshirt")
      assert_select "fieldset#shop-option-model", 0
      assert_select "label[for=shop-option-model]", text: /Model\s*\(required\)/
      assert_select "select#shop-option-model[name='options[model]'][required]" do
        assert_select "option[value='']", text: "Choose"
        assert_select "option", 8
        assert_select "option[value=m3][data-delta='3']", text: /Model 3\s*,\s*\+3 coins/
      end
    end
  end

  test "one polite live region holds the total, aria-live is not on the form, and nothing in the markup is inline script or style" do
    with_feature(:shop_options) do
      get shop_item_path("tshirt")
      assert_select "p[role=status][aria-live=polite] output#option-total", text: "Total 50 coins"
      assert_select "[aria-live]:not(turbo-frame)", 1, "the total is the one live region of the picker"
      assert_select "turbo-frame#address-card[aria-live=polite]", 1 # the address card announces what it loads (a separate card, not the form)
      assert_select "form[aria-live]", 0
      assert_select ".shop-options [onclick], .shop-options [style], .shop-options script", 0
      assert_select "[data-controller~=option-picker][data-option-picker-base-value='50'][data-option-picker-current-value='0'][data-option-picker-balance-value='500']"
      assert_select "input[type=radio][data-option-picker-target=choice][data-delta='5']", 1
      assert_select "form#order-form input[name=expected_coins][data-option-picker-target=expectedCoins]"
    end
  end

  test "the radios are tied to the order form, so they sit outside it in the markup and are still sent with it" do
    with_feature(:shop_options) do
      get shop_item_path("tshirt")
      assert_select "input[type=radio][name^='options[']:not([form=order-form])", 0
      assert_select "form#order-form"
    end
  end

  test "the price reads from X coins until every group has a pick, then the total; the grid says from too" do
    with_feature(:shop_options) do
      get shop_item_path("tshirt")
      assert_select "#confirm-price span[data-option-picker-target=from]:not([hidden])", text: "from"
      assert_select "#confirm-price [data-option-picker-target=price]", text: "50 coins"

      get_item_with_picks({ colour: "red", size: "l" })
      assert_select "#confirm-price span[data-option-picker-target=from][hidden]"
      assert_select "#confirm-price [data-option-picker-target=price]", text: "65 coins"
      assert_select "output#option-total", text: "Total 65 coins"
      assert_select "form#order-form input[name=expected_coins][value='65']"
      assert_select "button", text: /Place order for 65 coins/

      get shop_path
      assert_select ".shelf-item .item-tag__price", text: "from 50 coins", count: 1
      assert_select ".shelf-item .item-tag__price", text: "from 20 coins", count: 0
    end
  end

  test "a required group on its dearest choices reads from its cheapest, not from the base" do
    @shop.colour.update!(required: true)
    @shop.black.update!(coins_delta: 3)
    with_feature(:shop_options) do
      get shop_item_path("tshirt")
      assert_select "#confirm-price [data-option-picker-target=price]", text: "53 coins"
      assert_select "fieldset[data-min-delta='3']", 1
    end
  end

  test "the left-after line says how short a preselected total leaves the buyer and the button is marked, not removed" do
    @user.update_columns(verification_status: "verified")
    CoinTransaction.where(user_id: @user.id).delete_all
    give_coins(@user, 52)
    with_feature(:shop_options) do
      get_item_with_picks({ colour: "red" })
      assert_select "#confirm-after", text: "Short by 3 coins"
      assert_select "#option-short", text: /You need 3 coins more/
      assert_select "button[aria-disabled=true][aria-describedby~=option-short]", text: /Place order for 55 coins/
    end
  end

  # ---- what the request can carry ----

  test "the address bar carries no picks: a query string never preselects anything and never breaks the page" do
    with_feature(:shop_options) do
      [ "options[colour]=red", "options[colour][]=red", "options[colour][x]=y", "options=red", "options[colour]=nope", "options[nope]=red", "options[colour]=#{'a' * 10_000}" ].each do |query|
        get "/shop/items/tshirt?#{query}"
        assert_response :success, query
        assert_select "input[name='options[colour]'][checked][value='']", 1, query
        assert_select "output#option-total", text: "Total 50 coins"
      end
    end
  end

  test "a hostile or malformed set of picks sent with an order is dropped on the way back and the page opens with nothing preselected" do
    with_feature(:shop_options) do
      [ [ "red" ], { colour: [ "red" ] }, { colour: { x: "red" } }, { colour: "nope" }, { nope: "red" }, { colour: "a" * 10_000 } ].each do |picks|
        post_order_as @user, options: picks, expected_coins: "1"
        assert_response :redirect, picks.inspect
        follow_redirect!
        assert_response :success, picks.inspect
        assert_select "input[name='options[colour]'][checked][value='']", 1, picks.inspect
        assert_select "output#option-total", text: "Total 50 coins"
      end
    end
  end

  test "the picks left by a refusal are read once, by the item they were for, and only for a few minutes" do
    with_feature(:shop_options) do
      get_item_with_picks({ colour: "red" })
      assert_select "input#shop-option-colour-red[checked]"
      get shop_item_path("tshirt")
      assert_select "input#shop-option-colour-red[checked]", 0, "a refresh finds them used up"
      assert_select "input[name='options[colour]'][checked][value='']", 1

      post_order_as @user, options: { colour: "red" }, expected_coins: "1"
      get shop_item_path("keychain") # another page reads (and so uses up) what was left for the item
      get shop_item_path("tshirt")
      assert_select "input#shop-option-colour-red[checked]", 0, "picks left for one page are never shown on another"

      post_order_as @user, options: { colour: "red" }, expected_coins: "1"
      travel PickedOptions::PICKS_TTL + 1.minute
      get shop_item_path("tshirt")
      assert_select "input#shop-option-colour-red[checked]", 0, "old picks are not brought back"
    end
  end

  test "a refusal with no picks leaves nothing behind from an earlier one" do
    with_feature(:shop_options) do
      post_order_as @user, options: { colour: "red" }, expected_coins: "1"
      post_order_as @user, expected_coins: "1"
      follow_redirect!
      assert_select "input#shop-option-colour-red[checked]", 0
    end
  end

  test "a label with markup in it is escaped on the item page and in every attribute" do
    @shop.black.update!(label: %(<img src=x onerror=alert(1)>))
    @shop.colour.update!(label: %("><script>alert(2)</script>))
    with_feature(:shop_options) do
      get shop_item_path("tshirt")
      assert_not_includes response.body, "<img src=x"
      assert_not_includes response.body, "<script>alert(2)"
      assert_includes response.body, "&lt;img src=x onerror=alert(1)&gt;"
    end
  end

  # ---- the availability promise ----

  test "an item that ships shows the availability promise above the button, which points at it" do
    get shop_item_path("tshirt")
    assert_select "p#availability-notice.shop-notice", text: Shop::Options::Disclaimer::TEXT
    assert_select "button[aria-describedby~=availability-notice]", text: /Place order/
    assert_includes Shop::Options::Disclaimer::TEXT, "may be different from the one you select"
    assert_includes Shop::Options::Disclaimer::TEXT, "customs or import duties"
  end

  test "an item that neither ships nor has choices does not show it" do
    ShopItem.find_by!(key: "keychain").update!(requires_shipping: false)
    get shop_item_path("keychain")
    assert_response :success
    assert_select "#availability-notice", 0
    assert_select "button[aria-describedby~=availability-notice]", 0
  end

  test "an item with choices that does not ship shows it too" do
    ShopItem.find_by!(key: "tshirt").update!(requires_shipping: false)
    with_feature(:shop_options) do
      get shop_item_path("tshirt")
      assert_select "#availability-notice", 1
      assert_select "button[aria-describedby~=availability-notice]", text: /Place order/
    end
  end

  test "the shop grid says it once, under the intro, and not on each card" do
    get shop_path
    assert_select ".shop-notice", text: Shop::Options::Disclaimer::TEXT, count: 1
    assert_select ".shop-item .shop-notice", 0
  end

  test "the free sticker page carries no availability promise" do
    unlock_sticker!(@user)
    get new_shop_sticker_path
    assert_select ".shop-notice", 0
  end

  # ---- placing the order ----

  test "an order with picks is placed at the total, remembers its choices, and the page it lands on shows them" do
    with_feature(:shop_options) do
      get_item_with_picks({ colour: "red", size: "l" })
      key = key_on_page
      assert_difference -> { Order.count }, 1 do
        post_order_as @user, key: key, options: { colour: "red", size: "l" }, expected_coins: "65"
      end
      order = Order.find_by!(idempotency_key: key)
      assert_equal [ 65, 50 ], [ order.coins, order.base_coins ]
      assert_equal "Colour: Red; Size: L", order.options_labeled
      assert_equal 435, Coins::Balance.total(@user)

      follow_redirect!
      assert_select ".shop-choices li", text: "Colour: Red"
      assert_select ".shop-choices li", text: "Size: L"
      assert_select ".shop-sums", text: /65 coins \(includes 15 coins for choices\)/
    end
  end

  test "placing without picks when none are required makes a plain order at the base price" do
    with_feature(:shop_options) do
      get shop_item_path("tshirt")
      key = key_on_page
      post_order_as @user, key: key, expected_coins: "50"
      order = Order.find_by!(idempotency_key: key)
      assert_equal [ 50, false ], [ order.coins, order.options? ]
    end
  end

  test "a price that moved sends the buyer back to the item page with the picks made and the new total" do
    with_feature(:shop_options) do
      key = SecureRandom.hex(16)
      @shop.red.update!(coins_delta: 9)
      assert_no_difference -> { Order.count } do
        post_order_as @user, key: key, options: { colour: "red" }, expected_coins: "55"
      end
      assert_redirected_to shop_item_path("tshirt", draft: key)
      follow_redirect!
      assert_match(/price changed/i, response.body)
      assert_select "input#shop-option-colour-red[checked]"
      assert_select "form#order-form input[name=expected_coins][value='59']"
      assert_equal 500, Coins::Balance.total(@user)
    end
  end

  test "a missing required choice, an archived choice and a malformed value each refuse with a message and write nothing" do
    with_feature(:shop_options) do
      @shop.size.update!(required: true)
      key = SecureRandom.hex(16)
      assert_no_difference [ -> { Order.count }, -> { OrderOptionSelection.count } ] do
        post_order_as @user, key: key, options: { colour: "red" }
        assert_redirected_to shop_item_path("tshirt", draft: key)
        follow_redirect!
        assert_match(/Choose Size/, response.body)

        @shop.s.update!(active: false)
        post_order_as @user, key: key, options: { colour: "red", size: "s" }
        follow_redirect!
        assert_match(/S isn't available any more/, text_of_page)

        post_order_as @user, key: key, options: [ "red" ]
        assert_response :redirect
        post_order_as @user, key: key, options: { colour: [ "red" ] }
        assert_response :redirect
        follow_redirect!
        assert_match(/weren't in a form we could read/, text_of_page)
      end
    end
  end

  test "the same draft key twice makes one order and one charge" do
    with_feature(:shop_options) do
      key = SecureRandom.hex(16)
      2.times { post_order_as @user, key: key, options: { colour: "red" }, expected_coins: "55" }
      assert_equal 1, Order.where(idempotency_key: key).count
      assert_equal 445, Coins::Balance.total(@user)
    end
  end
end
