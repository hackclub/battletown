require "test_helper"
require_relative "../support/hca_address_helper"
require_relative "../support/orders_helper"

# The Armoury's "Ship to" (Shop::ShipTo): the player's addresses in a dropdown above the grid; the grid shows only what can be sent to the
# chosen address's country; checkout only offers addresses an item can be sent to and starts on the Armoury's choice; and the server refuses
# an order or an address change to a country the item can't go to, whatever the browser sends. Against a fake Hack Club Auth: a US home
# address (primary) and a UK school address.
class ShipToTest < ActionDispatch::IntegrationTest
  include HcaAddressHelper
  include OrdersTestHelper

  setup do
    @user = users(:onboarded)
    log_in_checkout_user!(@user, coins: 500)
    eligible!(@user)
    start_fake_hca(@user)
    @fake_hca.me_with(FakeHca.address("addr_home", primary: true), FakeHca.address("addr_school", "country" => "GB"))
    sign_in_for_address(@user)
    ShopItem.find_by!(key: "tshirt").update!(blocked_countries: %w[GB]) # not to the UK
  end

  teardown do
    stop_fake_hca
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def browse = get(shop_addresses_path(purpose: "browse"), headers: { "Turbo-Frame" => "ship-to-card" })

  def choose(address_id) = patch(shop_ship_to_path, params: { address_id: address_id })

  def shelf_keys
    get shop_path
    css_select(".shelf-item__open").map { |link| link["href"].split("/").last }
  end

  test "before any address is known the grid shows everything; the list then starts on the primary address and redraws the page once" do
    assert_includes shelf_keys, "tshirt"
    assert_select "turbo-frame#ship-to-card[src=?]", shop_addresses_path(purpose: "browse")

    browse
    assert_select "turbo-frame#ship-to-card select#ship-to-choice[name=address_id][form=ship-to-form]" do
      assert_select "option[selected][value=addr_home]"
      assert_select "option[value=addr_school]"
    end
    assert_select "turbo-stream[action=refresh]", 1, "the country was just chosen: the grid redraws"

    browse
    assert_select "turbo-stream", 0, "nothing changed, so no redraw (no loop)"
    assert_equal 1, @fake_hca.requests_for("GET", "/api/v1/me").size, "the list is looked up once and reused"
  end

  test "choosing the UK address hides what can't be sent there, without a word about it" do
    browse
    choose("addr_school")
    assert_redirected_to shop_path
    assert_equal({ "id" => "addr_school", "country" => "GB" }, session[:ship_to])
    assert_not_includes shelf_keys, "tshirt"
    assert_no_match(/can't be sent/, response.body)
    assert_select "#shop-item-tshirt-dialog", 0, "its pop-up is gone too"
  end

  test "an item only sent to some countries is shown only there, and a country that is neither blocked nor listed elsewhere sees everything else" do
    ShopItem.find_by!(key: "tshirt").update!(blocked_countries: nil, ships_to: %w[IN])
    browse
    assert_not_includes shelf_keys, "tshirt", "only sent to India: not shown to a US address"
    assert_includes shelf_keys, "poster", "no lists: shown"
  end

  test "an address id that is not one of the player's is refused, and the choice stays" do
    browse
    choose("addr_someone_else")
    assert_redirected_to shop_path
    assert_equal "addr_home", session.dig(:ship_to, "id")
  end

  test "a checkout's list replaced the Armoury's in the meantime: choosing looks the list up again" do
    browse
    AddressOffer.where(user_id: @user.id).delete_all
    choose("addr_school")
    assert_equal "GB", session.dig(:ship_to, "country")
  end

  test "checkout offers only the addresses the item can be sent to, and starts on the Armoury's choice when it qualifies" do
    browse
    choose("addr_school")
    get shop_addresses_path(checkout_params("tshirt")), headers: { "Turbo-Frame" => "address-card" }
    assert_select "select#address-choice option[value=addr_school]", 0, "the T-shirt can't go to the UK"
    assert_select "select#address-choice option[selected][value=addr_home]"

    ShopItem.find_by!(key: "tshirt").update!(blocked_countries: nil)
    get shop_addresses_path(checkout_params("tshirt")), headers: { "Turbo-Frame" => "address-card" }
    assert_select "select#address-choice option[selected][value=addr_school]", 1, "the Armoury's choice, not the primary address"
  end

  test "when none of the player's addresses qualify, checkout says which countries it can't go to" do
    ShopItem.find_by!(key: "tshirt").update!(blocked_countries: nil, ships_to: %w[IN]) # only sent to India
    get shop_addresses_path(checkout_params("tshirt")), headers: { "Turbo-Frame" => "address-card" }
    assert_select "#address-not-shippable", "This can't be sent to the US and the UK yet. Pick something else, or add an address in another country in Hack Club Auth."
    assert_select "select", 0
  end

  test "the server refuses an order to a country the item can't go to, even when the browser sends that address" do
    draft = SecureRandom.hex(16)
    get shop_addresses_path(checkout_params("tshirt", draft: draft)), headers: { "Turbo-Frame" => "address-card" }
    offer = AddressOffer.live_for(@user, draft)
    assert offer.find_address("addr_school"), "the stored list still holds every address"

    assert_no_difference -> { Order.count } do
      assert_raises(Orders::AddressNotShippable) do
        Orders::Place.call(user: @user, prize_key: "tshirt", idempotency_key: draft, address_id: "addr_school", address_required: true)
      end
    end
    assert_equal 500, Coins::Balance.total(@user), "no coins were taken"
  end
end
