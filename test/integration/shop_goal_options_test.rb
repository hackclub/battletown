require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

# Goals with a choice (the owner, 2026-12-09): the Armoury pop-up shows an item's choices where they change the price or the picture, "Set as goal"
# saves the picks, "Redeem" takes them to the item page through the session, and the dashboard follows the goal's price, picture and name.
class ShopGoalOptionsTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include ShopOptionsHelper
  include ShipImagesHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    verified!(@user)
    @user.update!(prize_key: "keychain")
    @shop = make_options_shop!
    Flipper.enable(:shop_options)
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

  def dialog(key = "tshirt") = "dialog#shop-item-#{key}-dialog"

  def red_picture!
    @shop.red.attach_image(ShipImages::Processor.call(upload_file(png_bytes(40, 40, [ 200, 30, 30 ])), config: ShopItems::Config.current))
    @shop.red.save!
    Prize.find("tshirt").option_groups.first.options.find { |option| option.key == "red" }
  end

  # --- the pop-up ---

  test "an item whose choices cost more shows them in its pop-up, ids prefixed with the item, tied to the one goal form" do
    give_coins(@user, 10)
    sign_in_as @user
    get shop_path
    assert_select dialog do
      assert_select ".item-sheet[data-controller='option-picker'][data-option-picker-art-value='cutout'][data-option-picker-balance-value='10']"
      assert_select "fieldset legend#shop-item-tshirt-shop-option-colour-legend", text: /Colour/
      assert_select "input[type=radio][name='options[colour]'][form='shop-item-tshirt-goal']", 3
      assert_select "input#shop-item-tshirt-shop-option-colour-red[data-delta='5']"
      assert_select "input#shop-item-tshirt-shop-option-size-l[data-delta='10']"
      assert_select "input[type=radio][required]", 0, "a goal may leave a required group open"
      assert_select "form#shop-item-tshirt-goal[action='#{shop_goal_path}']" do
        assert_select "input[name='prize_key'][value='tshirt']"
        assert_select "button[type=submit].btn[data-variant=primary]", text: "Set as goal"
        assert_select "button", text: "Redeem", count: 0
      end
      assert_select "progress[max='50'][value='10'][data-option-picker-target='progress']"
      assert_select "[data-option-picker-target='coinsText']", text: "10 / 50"
    end
    assert_select "[id^='shop-option-']", 0, "no unprefixed option ids on the Armoury"
  end

  test "two items with the same group keep their ids apart" do
    keychain = make_group!("keychain", key: "colour", label: "Colour")
    make_option!(keychain, key: "red", label: "Red", coins_delta: 3)
    Prize.reload!
    sign_in_as @user
    get shop_path
    ids = css_select("[id]").map { |node| node["id"] }
    assert_equal ids.uniq, ids, "duplicate ids: #{ids.tally.select { |_, n| n > 1 }.keys.inspect}"
    assert_select "input#shop-item-keychain-shop-option-colour-red"
    assert_select "input#shop-item-tshirt-shop-option-colour-red"
  end

  test "choices that change neither the price nor the picture stay off the pop-up, which keeps its one button" do
    @shop.red.update!(coins_delta: 0)
    @shop.large.update!(coins_delta: 0)
    give_coins(@user, 10)
    sign_in_as @user
    get shop_path
    assert_select dialog do
      assert_select ".shop-options", 0
      assert_select ".item-sheet[data-controller]", 0
      assert_select ".shop-sheet__actions .btn", 1
      assert_select "button", text: "Set as goal"
    end
  end

  test "a choice with its own picture brings the choices into the pop-up even when nothing costs more, each choice carrying its paths" do
    @shop.red.update!(coins_delta: 0)
    @shop.large.update!(coins_delta: 0)
    red = red_picture!
    sign_in_as @user
    get shop_path
    assert_select dialog do
      assert_select "input#shop-item-tshirt-shop-option-colour-red[data-image='#{red.image}'][data-cutout='#{red.cutout_image}']"
      assert_select "input#shop-item-tshirt-shop-option-colour-black[data-image]", 0
      assert_select "img.item-sheet__image[data-option-picker-target='art']"
      assert_select "[data-option-picker-target='emoji'][hidden]" if Prize.find("tshirt").image.present?
    end
  end

  test "once you can afford the item at all, Redeem sits next to Set as goal in the same form and posts to the hand-over" do
    give_coins(@user, 50)
    sign_in_as @user
    get shop_path
    assert_select "#{dialog} form#shop-item-tshirt-goal" do
      assert_select "button[type=submit][formaction='#{shop_item_choose_path('tshirt')}'].btn[data-variant=primary]", text: "Redeem"
      assert_select "button[type=submit]:not([data-variant=primary])", text: "Set as goal"
    end
  end

  # 55 coins on a goal of L (+10): the pop-up draws 55 / 60, so a "Redeem" there would lead only to "Short by 5 coins" on the item page.
  test "Redeem is drawn hidden when the goal's chosen total is past the balance, with the goal button primary, for the picker to bring back" do
    @user.update!(prize_key: "tshirt", prize_options: { "size" => "l" })
    give_coins(@user, 55)
    sign_in_as @user
    get shop_path
    assert_select "#{dialog} form#shop-item-tshirt-goal" do
      assert_select "button[type=submit][hidden][data-option-picker-target='redeem']", text: "Redeem"
      assert_select "button[type=submit][hidden].btn[data-variant=primary][data-option-picker-target~='update'][data-option-picker-target~='goal']", text: "Update goal"
    end
    assert_select "#{dialog} [data-option-picker-target='coinsText']", text: "55 / 60"
  end

  test "Redeem shows when what is chosen is within the balance, and Set as goal is the picker's goal button" do
    give_coins(@user, 55)
    sign_in_as @user
    get shop_path
    assert_select "#{dialog} form#shop-item-tshirt-goal" do
      assert_select "button[type=submit][data-option-picker-target='redeem']:not([hidden])", text: "Redeem"
      assert_select "button[type=submit][data-option-picker-target='goal']:not([data-variant=primary])", text: "Set as goal"
    end
  end

  test "with choices the pop-up's coins and hours are a polite live region, and without them they are not" do
    give_coins(@user, 10)
    sign_in_as @user
    get shop_path
    assert_select "#{dialog} .meter__head[aria-live='polite'] [data-option-picker-target='coinsText']"
    assert_select "#{dialog('keychain')} .meter__head:not([aria-live])"
  end

  test "on your goal the pop-up starts on the goal's picks and says Your goal, with Update goal ready for when the picks change" do
    @user.update!(prize_key: "tshirt", prize_options: { "colour" => "red" })
    give_coins(@user, 10)
    sign_in_as @user
    get shop_path
    assert_select dialog do
      assert_select ".item-sheet[data-option-picker-saved-value='options[colour]=red']"
      assert_select "input#shop-item-tshirt-shop-option-colour-red[checked]"
      assert_select "button[disabled][data-option-picker-target='kept']", text: "Your goal"
      assert_select "button[type=submit][hidden][data-option-picker-target~='update']", text: "Update goal"
      assert_select "progress[max='55']"
      assert_select "[data-option-picker-target='coinsText']", text: "10 / 55"
    end
  end

  # --- saving ---

  test "Set as goal saves the picks with the prize, and the notice and the dashboard name the choice and follow its price" do
    sign_in_as @user
    patch shop_goal_path, params: { prize_key: "tshirt", options: { colour: "red", size: "" } }
    assert_redirected_to dashboard_path
    assert_equal [ "tshirt", { "colour" => "red" } ], [ @user.reload.prize_key, @user.prize_options ]
    assert_equal "8BitDo Pro 2 (Red) is your goal now.", flash[:notice]
    follow_redirect!
    assert_select "#{dialog} .item-tag__name", text: "8BitDo Pro 2 (Red)"
    assert_select "#{dialog} .item-tag__price", text: /55/
    assert_select "#{dialog} progress[max='55']"
    assert_select ".stage__prize .visually-hidden", text: /8BitDo Pro 2 \(Red\)/
    assert_select "#{dialog} .shop-options", 0, "the dashboard's copy shows the goal, it does not pick"
  end

  test "the dashboard shows the picked choice's picture, on the stage and in the pop-up" do
    red = red_picture!
    @user.update!(prize_key: "tshirt", prize_options: { "colour" => "red" })
    sign_in_as @user
    get dashboard_path
    assert_select ".stage__prize img.stage__prize-image[src='#{red.cutout_image}']"
    assert_select "#{dialog} img.item-sheet__image[src='#{red.cutout_image}']"
  end

  test "Set as goal refuses a choice the item does not offer or a malformed one, says to pick again, and keeps the goal as it was" do
    @user.update!(prize_key: "tshirt", prize_options: { "colour" => "red" })
    sign_in_as @user
    [ { colour: "teal" }, { colour: [ "red" ] }, { "a" * 50 => "red" } ].each do |options|
      patch shop_goal_path, params: { prize_key: "tshirt", options: options }
      assert_redirected_to shop_path
      assert_equal "That choice isn't offered any more: pick again.", flash[:alert]
      assert_equal [ "tshirt", { "colour" => "red" } ], [ @user.reload.prize_key, @user.prize_options ]
    end
  end

  # The item can still be the goal; only the choice went while the pop-up was open, so the alert must not say the item can't.
  test "a choice archived while the pop-up was open is refused with pick again, not that the item can't be the goal" do
    sign_in_as @user
    @shop.large.update!(active: false)
    patch shop_goal_path, params: { prize_key: "tshirt", options: { size: "l" } }
    assert_redirected_to shop_path
    assert_equal "That choice isn't offered any more: pick again.", flash[:alert]
    assert_equal [ "keychain", {} ], [ @user.reload.prize_key, @user.prize_options ]
  end

  test "an item that can't be the goal still says so, choices or not" do
    sign_in_as @user
    ShopItem.find_by!(key: "tshirt").update!(active: false)
    patch shop_goal_path, params: { prize_key: "tshirt", options: { colour: "red" } }
    assert_equal "That item can't be your goal.", flash[:alert]
    assert_equal "keychain", @user.reload.prize_key
  end

  test "Set as goal without choices on another item clears the old item's picks" do
    @user.update!(prize_key: "tshirt", prize_options: { "colour" => "red" })
    sign_in_as @user
    patch shop_goal_path, params: { prize_key: "keychain" }
    assert_equal [ "keychain", {} ], [ @user.reload.prize_key, @user.prize_options ]
  end

  # --- Redeem and the item page ---

  test "Redeem hands the picks to the item page through the session, never the address, and the page opens on them" do
    give_coins(@user, 100)
    sign_in_as @user
    patch shop_item_choose_path("tshirt"), params: { prize_key: "tshirt", options: { colour: "red", size: "l" } }
    assert_redirected_to shop_item_path("tshirt")
    assert_no_match(/red|colour|options/, response.location)
    follow_redirect!
    assert_select "input#shop-option-colour-red[checked]"
    assert_select "input#shop-option-size-l[checked]"
    assert_select "#option-total", text: "Total 65 coins"
    get shop_item_path("tshirt")
    assert_select "input#shop-option-colour-red[checked]", 0, "the picks are used once"
  end

  test "a malformed Redeem still opens the item page, with nothing picked" do
    give_coins(@user, 100)
    sign_in_as @user
    patch shop_item_choose_path("tshirt"), params: { options: { colour: [ "red" ] } }
    assert_redirected_to shop_item_path("tshirt")
    follow_redirect!
    assert_select "input[name='options[colour]'][checked][value='red']", 0
  end

  test "the item page of your goal starts on the goal's picks when nothing was handed over" do
    @user.update!(prize_key: "tshirt", prize_options: { "size" => "l" })
    give_coins(@user, 100)
    sign_in_as @user
    get shop_item_path("tshirt")
    assert_select "input#shop-option-size-l[checked]"
    assert_select "#option-total", text: "Total 60 coins"
  end

  test "the item page shows the picked choice's picture and strikes through the old total, the item's old price plus each pick's old surcharge" do
    travel_to SaleHelper::DURING_SALE
    red = red_picture!
    ShopItem.find_by!(key: "tshirt").update!(coins: 40, was_coins: 50)
    @shop.red.update!(was_coins_delta: 9)
    @user.update!(prize_key: "tshirt", prize_options: { "colour" => "red" })
    give_coins(@user, 100)
    sign_in_as @user
    get shop_item_path("tshirt")
    assert_select ".shop-confirm__art img.shop-item__image[src='#{red.image}'][data-option-picker-target='art']"
    assert_select "section[data-option-picker-was-base-value='50'][data-option-picker-art-value='image']"
    assert_select "#confirm-price [data-option-picker-target='sale']:not([hidden]) s.sale-was[data-option-picker-target='was']", text: "59 coins"
    assert_select "#confirm-price [data-option-picker-target='price']", text: "45 coins"
    assert_select "input#shop-option-colour-red[data-was-delta='9']"
  end
end
