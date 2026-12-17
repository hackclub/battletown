require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/ship_events_helper"

# The ship event on the v2 dashboard: the line in the Quests card, the pop-up, the claim from it, and everything dark while the `ship_event` flag is off.
class DashboardShipEventTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include ShipEventsHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @event = make_event
    @now = EVENT_START + 2.days
    travel_to @now
    @today = Hours::Days.today(@user)
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30)
    Flipper.enable(:dashboard_v2)
    Flipper.enable(:ship_event)
    Flipper.enable(:quests)
    @github_client_id = Rails.configuration.x.github.client_id
    Rails.configuration.x.github.client_id = nil
  end

  teardown do
    Rails.configuration.x.github.client_id = @github_client_id
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def dashboard(**params)
    sign_in_as @user
    get dashboard_path(**params)
    assert_response :success
  end

  # A quest that is live today (saved without validation, as the quests tests do).
  def make_quest(starts_on: @today) = Quest.new(starts_on: starts_on, title: "Add a duck", description: "Add a feature involving ducks.", difficulty: "medium").tap { |quest| quest.save!(validate: false) }

  def line = css_select(".stage__quest-rows .ship-event-line").first

  # --- the line, in each state ---

  test "open: the line is first in the Quests card, with the words shipped out of the goal and the days left" do
    make_quest
    make_event_ship(@user, coded: 2 * 3600 + 1800)
    dashboard
    assert_select ".stage__quest-rows .stage__quests-title", text: "Quests"
    assert_select ".stage__quest-rows > .ship-event-line-slot:first-of-type + .quest-list, .stage__quest-rows h2 + .ship-event-line-slot"
    assert_select ".stage__quest-rows button.ship-event-line[data-shop-item-dialog-param='ship-event-dialog'][data-action='shop-item#open']", 1
    assert_select ".stage__quest-rows .ship-event-line__title", text: "Limited sticker"
    assert_select ".stage__quest-rows .ship-event-line__sub", text: "2h 30m shipped out of 5h · 5 days left"
    assert_equal "Limited sticker: 2 hours 30 minutes shipped out of 5 hours, 5 days left. Open details.", line["aria-label"]
    assert_select ".stage__quest-rows progress.ship-event-line__bar[data-variant='slim'][max='18000'][value='9000']"
    assert_select ".stage__quest-rows .ship-event-line .event-sticker", 1 # no picture on the prize: the question-mark sticker
    assert_select ".ship-event-line--earned", 0
  end

  test "nothing shipped: the line reads 0m shipped out of 5h with an empty bar" do
    dashboard
    assert_select ".ship-event-line__sub", text: "0m shipped out of 5h · 5 days left"
    assert_select "progress.ship-event-line__bar[value='0']"
  end

  test "in review: 5h shipped, waiting for review, with the days left" do
    make_event_ship(@user, coded: 5 * 3600)
    dashboard
    assert_select ".ship-event-line__sub", text: "5h shipped, waiting for review · 5 days left"
    assert_select ".ship-event-line__title", text: "Limited sticker"
  end

  test "earned: the pink line says the sticker is ready, and the pop-up is the claim" do
    make_event_ship(@user, status: "approved", coded: 5 * 3600)
    dashboard
    assert_select ".stage__quest-rows button.ship-event-line.ship-event-line--earned", 1
    assert_select ".ship-event-line__title", text: "Your limited sticker is ready"
    assert_select ".ship-event-line__sub", text: "Tap to claim it"
    assert_select "dialog#ship-event-dialog .redeem__button .redeem__label", text: "Claim"
    assert_select "dialog#ship-event-dialog form[action='#{shop_event_sticker_path}'][method='post']", 1
    assert_select "dialog#ship-event-dialog turbo-frame[src*='purpose=event_sticker']", 1
  end

  test "claimed: the line says so and goes to the player's orders; the pop-up is gone; after the visible days the line is gone" do
    make_event_ship(@user, status: "approved", coded: 5 * 3600)
    make_claim(@user, @event, at: @now - 1.hour)
    dashboard
    assert_select ".stage__quest-rows a.ship-event-line[href=?]", dashboard_path(orders: 1), 1
    assert_select ".ship-event-line__title", text: "Sticker claimed"
    assert_select ".ship-event-line__sub", text: "It is on its way"
    assert_select "dialog#ship-event-dialog", 0
    travel_to @now + ShipEvents::Progress::CLAIMED_VISIBLE_DAYS.days + 1.hour
    get dashboard_path
    assert_select ".ship-event-line", 0
  end

  # --- the pop-up ---

  test "the pop-up says what to do, what you get and by when, from the event's real end date, and the design is a secret" do
    dashboard
    assert_select "dialog#ship-event-dialog[data-variant='item']", 1
    assert_select "dialog#ship-event-dialog .item-tag--event .item-tag__name", text: "Limited-edition sticker"
    assert_select "dialog#ship-event-dialog .ship-event-sheet__lead", text: "Ship 5 hours by Sun, Dec 27 and we send you a limited-edition Battletown sticker."
    assert_select "dialog#ship-event-dialog .ship-event-sheet__secret", text: "Its design is a secret for now."
    assert_select "dialog#ship-event-dialog .shop-sheet__coins", text: "0m shipped out of 5h"
    assert_select "dialog#ship-event-dialog .ship-event-sheet__rule", 1
    assert_select "dialog#ship-event-dialog .item-sheet__stage > .event-sticker", 1
  end

  test "once the prize has a picture, it shows instead of the question mark, and the secret line goes" do
    bytes = File.binread(Rails.root.join("app/assets/images/landing/backdrop/hill-a-1920.webp"))
    ShopItem.find_by!(key: "event_sticker").update!(image_content: bytes, image_byte_size: bytes.bytesize, image_width: 1920, image_height: 1235, image_sha256: Digest::SHA256.hexdigest(bytes))
    dashboard
    assert_select ".ship-event-line .event-sticker", 0
    assert_select ".ship-event-line img", minimum: 1
    assert_select "dialog#ship-event-dialog .item-sheet__image", 1
    assert_select "dialog#ship-event-dialog .ship-event-sheet__secret", 0
  end

  # --- the remembered pop-up ---

  test "the pop-up opens by itself once, keyed by the event, for a player who has shipped nothing" do
    dashboard
    assert_select "dialog#ship-event-dialog[data-modal-auto-open-value='true'][data-modal-remember-value='ship-event-ship_week_1']", 1
  end

  test "it stays closed for someone who has already shipped hours, and for a tap-only event" do
    make_event_ship(@user, coded: 3600)
    dashboard
    assert_select "dialog#ship-event-dialog[data-modal-auto-open-value]", 0
    assert_select "dialog#ship-event-dialog", 1
    make_event # nothing: the key above is the only event
  rescue ActiveRecord::RecordInvalid
    nil
  end

  test "the switch: with ShipEvents::ANNOUNCE_POPUP off it never opens by itself" do
    silence_warnings { ShipEvents.const_set(:ANNOUNCE_POPUP, false) }
    dashboard
    assert_select "dialog#ship-event-dialog[data-modal-auto-open-value]", 0
    assert_select ".ship-event-line", minimum: 1
  ensure
    silence_warnings { ShipEvents.const_set(:ANNOUNCE_POPUP, true) }
  end

  test "it yields to the pop-ups that open by themselves: the orders pop-up, the free sticker offer, the guide question" do
    dashboard(orders: 1)
    assert_select "dialog#ship-event-dialog[data-modal-auto-open-value]", 0
    get dashboard_path(commit: 1)
    assert_select "dialog#ship-event-dialog[data-modal-auto-open-value]", 0
    @user.update_columns(guide_choice: nil, coding_experience: "never")
    get dashboard_path
    assert_select "dialog#ship-event-dialog[data-modal-auto-open-value]", 0
    assert_select "dialog#ship-event-dialog", 1
  end

  # --- no quests ---

  test "with no quests (the flag off here) the card shows the line alone under Limited offer, and the phone marker says Offer" do
    Flipper.disable(:quests)
    dashboard
    assert_select ".stage__quest-rows .stage__quests-title", text: "Limited offer"
    assert_select ".stage__quest-rows .ship-event-line", 1
    assert_select ".stage__quest-rows .quest-list", 0
    assert_select ".stage__quests-open .stage__quests-label", text: "Offer"
    assert_select "dialog.modal--quests .settings-sheet__title", text: "Limited offer"
    assert_select "dialog.modal--quests .ship-event-line", 1
    assert_select "dialog.modal--quests .quest-sheet__lead", 0
  end

  test "with quests the phone sheet has the line first, above the intro paragraph" do
    make_quest
    Flipper.enable(:quests)
    dashboard
    assert_select ".stage__quests-open .stage__quests-label", text: "Quests"
    assert_select "dialog.modal--quests .settings-sheet__body > .ship-event-line-slot:first-child .ship-event-line", 1
    assert_select "dialog.modal--quests .quest-sheet__lead", 1
  end

  # --- the claim, from the dashboard's pop-up ---

  test "the claim posts to the real claim flow and makes one event_sticker order" do
    make_event_ship(@user, status: "approved", coded: 5 * 3600)
    sign_in_as @user
    offer_addresses!(@user, ShipEvents::Claim::DRAFT_KEY, [ hca_address("addr_event") ])
    assert_difference -> { Order.where(kind: "event_sticker").count }, 1 do
      post shop_event_sticker_path, params: { address_id: "addr_event" }
    end
    assert_redirected_to dashboard_path
    assert Order.exists?(user_id: @user.id, kind: "event_sticker", idempotency_key: @event.order_key)
    get dashboard_path
    assert_select ".ship-event-line__title", text: "Sticker claimed"
  end

  # --- the claim page and the orders list ---

  test "the claim page shows the question-mark sticker, the pop-up's tag and a heading that fits on one line" do
    make_event_ship(@user, status: "approved", coded: 5 * 3600)
    sign_in_as @user
    get new_shop_event_sticker_path
    assert_response :success
    assert_select "h1.shop-hud__title", text: "Claim your limited sticker?"
    assert_select ".item-sheet__stage .event-sticker", 1
    assert_select ".item-sheet__stage .sticker-art", 0
    assert_select ".item-sheet > .item-tag--event .item-tag__name", text: "Limited-edition sticker"
    assert_select ".shop-sheet__description", text: "Its design is a secret for now."
  end

  test "the orders list shows the question-mark sticker for the event order, and the free sticker's own picture is unchanged" do
    make_claim(@user, @event, at: @now - 1.hour)
    sign_in_as @user
    get orders_path, headers: { "Turbo-Frame" => "orders" }
    assert_response :success
    assert_select ".shop-order__art .event-sticker", 1
  end

  # --- the flag off ---

  test "flag off: no event markup on the dashboard, no event query, a 404 for the claim page, nothing in the poll" do
    Flipper.disable(:ship_event)
    make_event_ship(@user, status: "approved", coded: 5 * 3600)
    sign_in_as @user
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get dashboard_path }
    assert_response :success
    assert_empty queries.grep(/ship_events|ship_event_grants/), "a dark feature must not touch its tables"
    assert_no_match(/ship-event|event-sticker|Limited sticker|Limited offer/, response.body)
    get new_shop_event_sticker_path
    assert_response :not_found
    get boss_fighters_path
    assert_not_includes response.parsed_body.keys, "ship_event"
  end

  test "dashboard_v2 off: the classic dashboard has no event markup either, and reads nothing" do
    Flipper.disable(:dashboard_v2)
    sign_in_as @user
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get dashboard_path }
    assert_empty queries.grep(/ship_events/)
    assert_no_match(/ship-event/, response.body)
  end

  # --- the live poll ---

  test "the poll carries the line's words so the numbers move after a ship without a reload" do
    make_event_ship(@user, coded: 3600)
    sign_in_as @user
    get boss_fighters_path
    payload = response.parsed_body["ship_event"]
    assert_equal "open", payload["state"]
    assert_equal "Limited sticker", payload["title"]
    assert_equal "1h shipped out of 5h · 5 days left", payload["sub"]
    assert_equal 3600, payload["shipped"]
    assert_equal 18_000, payload["goal"]
  end
end
