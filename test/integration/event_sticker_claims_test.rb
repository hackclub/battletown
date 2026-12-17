require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/ship_events_helper"

# The ship event's claim page and claim: the free sticker's page with the event's own words, behind the `ship_event` flag, only once earned.
class EventStickerClaimsTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include ShipEventsHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @event = make_event
    travel_to EVENT_START + 2.days
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def earn! = make_event_ship(@user, status: "approved", coded: 5 * 3600, submitted_at: EVENT_START + 1.day)

  test "with the flag off the page and the claim are a plain 404, and nothing is written" do
    earn!
    get new_shop_event_sticker_path
    assert_response :not_found
    assert_no_difference "Order.count" do
      post shop_event_sticker_path, params: { address_id: "addr_x" }
    end
    assert_response :not_found
  end

  test "the claim routes need a signed-in player" do
    Flipper.enable(:ship_event)
    reset!
    get new_shop_event_sticker_path
    assert_response :redirect
    assert_no_match(/event_sticker/, response.location)
    post shop_event_sticker_path
    assert_response :redirect
    assert_equal 0, Order.where(kind: "event_sticker").count
  end

  test "before it is earned the page goes back to the dashboard with the reason, and the claim writes nothing" do
    with_feature(:ship_event) do
      get new_shop_event_sticker_path
      assert_redirected_to dashboard_path
      assert_match(/Ship 5 hours to earn this sticker/, flash[:alert])
      offer_addresses!(@user, ShipEvents::Claim::DRAFT_KEY, [ hca_address("addr_event") ])
      assert_no_difference "Order.count" do
        post shop_event_sticker_path, params: { address_id: "addr_event" }
      end
      assert_redirected_to dashboard_path
      assert_match(/Ship 5 hours/, flash[:alert])
    end
  end

  test "waiting for review is said as its own thing" do
    make_event_ship(@user, status: "submitted", coded: 5 * 3600)
    with_feature(:ship_event) do
      get new_shop_event_sticker_path
      assert_redirected_to dashboard_path
      assert_match(/waiting for review/, flash[:alert])
    end
  end

  test "earned: the page is the free sticker's page with the address step, and the claim goes through" do
    earn!
    with_feature(:ship_event) do
      get new_shop_event_sticker_path
      assert_response :success
      assert_select "form#event-sticker-form", 1
      assert_select "h1", text: /Claim your limited edition battletown sticker\?/i
      assert_select ".sticker-claim .item-sheet > .item-tag h2.item-tag__name", text: "Limited sticker"
      assert_select "#event-sticker-reason", 1
      assert_select "turbo-frame[src*='purpose=event_sticker']", 1
      offer_addresses!(@user, ShipEvents::Claim::DRAFT_KEY, [ hca_address("addr_event") ])
      assert_difference "Order.where(kind: 'event_sticker').count", 1 do
        post shop_event_sticker_path, params: { address_id: "addr_event" }
      end
      assert_redirected_to dashboard_path
      assert_match(/Sticker claimed/, flash[:notice])
      assert_equal 0, Order.find_by!(user: @user, kind: "event_sticker").coins
    end
  end

  test "claiming twice is refused with a message, and a claimed player is sent to their orders" do
    earn!
    with_feature(:ship_event) do
      offer_addresses!(@user, ShipEvents::Claim::DRAFT_KEY, [ hca_address("addr_event") ])
      post shop_event_sticker_path, params: { address_id: "addr_event" }
      offer_addresses!(@user, ShipEvents::Claim::DRAFT_KEY, [ hca_address("addr_event") ])
      assert_no_difference "Order.count" do
        post shop_event_sticker_path, params: { address_id: "addr_event" }
      end
      assert_redirected_to dashboard_path
      assert_match(/already claimed/, flash[:alert])
      get new_shop_event_sticker_path
      assert_redirected_to your_orders_path
    end
  end

  test "posting with no address chosen is refused" do
    earn!
    with_feature(:ship_event) do
      assert_no_difference "Order.count" do
        post shop_event_sticker_path, params: { address_id: "" }
      end
      assert_redirected_to dashboard_path
      assert flash[:alert].present?
    end
  end

  test "the address lookup for the event sticker offers nothing until it is earned, or once claimed, or with the flag off" do
    with_feature(:ship_event) do
      get shop_addresses_path(purpose: "event_sticker")
      assert_response :not_found
      earn!
      get shop_addresses_path(purpose: "event_sticker")
      assert_response :success
    end
    get shop_addresses_path(purpose: "event_sticker")
    assert_response :not_found
  end

  test "the free sticker's own page still says what it said" do
    unlock_sticker!(@user)
    get new_shop_sticker_path
    assert_select "form#sticker-form", 1
    assert_select "#sticker-reason", 1
    assert_select "h1", text: /Claim your free Battletown sticker/
  end
end
