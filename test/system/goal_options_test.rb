require "application_system_test_case"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

# Goals with a choice in a real browser (the owner, 2026-12-09): picking a choice in the Armoury pop-up moves its picture, progress bar and hours,
# Set as goal saves it, and the dashboard follows; on your goal the pop-up says "Update goal" once the picks differ.
class GoalOptionsSystemTest < ApplicationSystemTestCase
  include ShopTestHelper
  include ShopOptionsHelper
  include ShipImagesHelper

  setup do
    @user = users(:onboarded)
    verified!(@user)
    @user.update_columns(prize_key: "keychain")
    give_coins(@user, 10)
    @shop = make_options_shop!
    @shop.red.attach_image(ShipImages::Processor.call(upload_file(png_bytes(40, 40, [ 200, 30, 30 ])), config: ShopItems::Config.current))
    @shop.red.save!
    Flipper.enable(:shop_options)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    sign_in_through_alert
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def open_tshirt
    visit shop_path
    find(".shelf-item", text: /8BitDo Pro 2/i).click
    assert_selector "dialog#shop-item-tshirt-dialog[open]"
  end

  test "picking a choice in the pop-up moves its numbers and picture, Set as goal saves it, and the dashboard follows" do
    open_tshirt
    within "dialog[open]" do
      assert_selector ".shop-sheet__coins", text: "10 / 50"
      art = find("img.item-sheet__image", visible: :all)
      base_src = art[:src]

      choose "L, +10 coins", allow_label_click: true
      assert_selector ".shop-sheet__coins", text: "10 / 60"
      assert_equal "60", find("progress.progress__bar")[:max]
      assert_selector ".progress__text", text: "about #{Prize.hours_for(50).round} hours left"

      choose "Red, +5 coins", allow_label_click: true
      assert_selector ".shop-sheet__coins", text: "10 / 65"
      assert_match %r{/shop/items/tshirt/options/colour/red/image\?.*cutout=1}, find("img.item-sheet__image")[:src]
      choose "Black", allow_label_click: true
      assert_equal base_src, find("img.item-sheet__image", visible: :all)[:src] if base_src.present?
      assert_selector ".shop-sheet__coins", text: "10 / 60"

      click_button "Set as goal"
    end

    assert_current_path dashboard_path
    assert_text "8BitDo Pro 2 (Black, L) is your goal now."
    assert_equal({ "colour" => "black", "size" => "l" }, @user.reload.prize_options)
    find(".stage__prize").click
    within "dialog#shop-item-tshirt-dialog[open]" do
      assert_selector "h2.item-tag__name", text: /8BitDo Pro 2 \(Black, L\)/i # drawn in lowercase
      assert_selector ".item-tag__price", text: "60"
      assert_selector ".shop-sheet__coins", text: "10 / 60"
      assert_link "Swap prize"
    end
  end

  test "Redeem steps aside while the chosen total is past the coins, and comes back when it is not" do
    give_coins(@user, 45) # 55 in all: the item is 50, L makes it 60
    open_tshirt
    within "dialog[open]" do
      assert_button "Redeem"
      assert_no_selector "button.btn[data-variant=primary]", text: "Set as goal"

      choose "L, +10 coins", allow_label_click: true
      assert_selector ".shop-sheet__coins", text: "55 / 60"
      assert_no_button "Redeem"
      assert_selector "button.btn[data-variant=primary]", text: "Set as goal"

      choose "M", allow_label_click: true
      assert_button "Redeem"
      assert_no_selector "button.btn[data-variant=primary]", text: "Set as goal"
    end
  end

  test "on your goal the pop-up starts on its picks, and Update goal appears only once they differ" do
    @user.update_columns(prize_key: "tshirt", prize_options: { "size" => "l" })
    open_tshirt
    within "dialog[open]" do
      assert find("#shop-item-tshirt-shop-option-size-l", visible: :all).checked?
      assert_button "Your goal", disabled: true
      assert_no_button "Update goal"

      choose "M", allow_label_click: true
      assert_button "Update goal"
      assert_no_button "Your goal", disabled: true
      choose "L, +10 coins", allow_label_click: true
      assert_button "Your goal", disabled: true
      assert_no_button "Update goal"

      choose "Red, +5 coins", allow_label_click: true
      click_button "Update goal"
    end
    assert_current_path dashboard_path
    assert_text "8BitDo Pro 2 (Red, L) is your goal now."
    assert_match %r{/shop/items/tshirt/options/colour/red/image\?.*cutout=1}, find(".stage__prize img.stage__prize-image", visible: :all)[:src]
  end
end
