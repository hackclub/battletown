# A person's own orders: the list, one order's page, place (Orders::Place -> Shop::Purchase, behind the waiting-orders cap) and
# cancel (Orders::Cancel, only while requested). Every lookup goes through current_user.orders, so someone else's order id is
# a plain 404.
#
# The list is not a page: it is the "Your orders" pop-up on the dashboard and the Armoury (orders/_dialog, a <dialog> with one Turbo Frame "orders",
# rendered by layouts/_account_menu). GET /shop/orders answers a Turbo Frame request for "orders" with the list and nothing else; any other GET of it,
# and the old /orders addresses (`moved`), redirect to /dashboard?orders=1 (`your_orders_path`), where the pop-up opens by itself. Cancelling from
# inside the pop-up draws the list again with the result in it (the pop-up stays open); from the order's own page it goes back there as before. The buyer sees plain status words and dates only: a hold reads as "Requested", and staff notes, reason codes
# and the staff history never reach these pages.
#
# The choices on an order (colour, size: plans/shop-options.md) are picked on the item page and can be changed here (`options`, `update_options`)
# while the order is still `requested`, through Orders::ChangeOptions: a dearer choice costs the difference, a cheaper one gives it back.
#
# Physical orders also carry a shipping address (projects/battletown/specs/contract.md, "Shipping addresses"): chosen at checkout from the person's own
# Hack Club Auth addresses, shown on their order page, and changeable (`address`, `update_address`) until the order is sent.
class OrdersController < ApplicationController
  NO_OPTION_CHANGE = "The choices on this order can't be changed any more.".freeze
  # An order the team is looking at (staff put it on hold): the buyer reads it as Requested but has no Change choices or Cancel button, and is told why in
  # words that do not name the hold itself (order_page_test: a hold never shows as such). The order page shows the same line.
  ORDER_PAUSED = "We're looking at this order, so it can't be changed or canceled right now. We'll be in touch.".freeze

  include PickedOptions

  # The id of the pop-up's Turbo Frame (orders/_dialog, orders/index).
  FRAME_ID = "orders".freeze

  before_action :require_login, :require_onboarded
  helper_method :buyer_can_change_options?

  # The list, for the pop-up's frame only. Anything else (a bookmark, a new tab, an old link) goes to the pop-up on the dashboard.
  def index
    return redirect_to(your_orders_path) unless orders_frame?

    render_orders_frame
  end

  # The list page's old addresses: /orders and /orders/ go to the pop-up, /orders/:id (and anything under it) to that order's own page, where the
  # lookup through current_user.orders makes another person's id a 404. A 302, so a browser does not remember it.
  def moved
    id = params[:rest].to_s[%r{\A(\d{1,18})(?:/|\z)}, 1]
    redirect_to(id ? order_path(id) : your_orders_path)
  end

  def show
    @order = current_user.orders.includes(:address, :current_option_selections).find(params[:id])
    @events = @order.events.for_buyer.oldest_first.to_a
    response.headers["Cache-Control"] = "no-store" if @order.address
  end

  # Physical items are placed together with the address picked on the confirm page (`address_id`, an id from the person's own
  # unexpired offer; address text from a browser is never read). Back, refresh and a double click make one order.
  def create
    prize = Prize.find(text_param(:prize_key))
    shipped = prize.present? && prize.requires_shipping?
    order = Orders::Place.call(user: current_user, prize_key: text_param(:prize_key), idempotency_key: text_param(:idempotency_key),
                               address_id: text_param(:address_id), address_required: shipped, expected_coins: expected_coins, options: params[:options])
    redirect_to order_path(order), notice: placed_notice(order, shipped)
  rescue Orders::AddressError => error
    hand_over_picks("item:#{prize.key}", submitted_options)
    redirect_to shop_item_path(prize.key, draft: text_param(:idempotency_key)), alert: error.message
  rescue Shop::PriceChanged, Shop::OptionsError => error
    # Back to the item page with the picks still made and the new total shown: nothing is lost and nothing was charged. Picks that no longer
    # resolve are dropped there, and a malformed value is not carried at all. They travel in the session, not the address (PickedOptions).
    hand_over_picks("item:#{prize.key}", submitted_options) if prize
    redirect_to prize ? shop_item_path(prize.key, draft: text_param(:idempotency_key)) : shop_path, alert: error.message
  rescue Shop::Error => error
    redirect_to shop_path, alert: error.message
  end

  def cancel
    order = current_user.orders.find(params[:id])
    Orders::Cancel.call(order: order, by: current_user, as: :buyer)
    notice = order.coins.positive? ? "Order canceled. Your coins are back." : "Order canceled."
    return render_orders_frame(notice: notice) if orders_frame?

    redirect_to back_to(order), notice: notice
  rescue Shop::Error => error
    return render_orders_frame(alert: error.message, status: :unprocessable_content) if orders_frame?

    redirect_to back_to(order), alert: error.message
  end

  # "Change address": the page of a dropdown that loads the addresses saved in Hack Club Auth (the address step, ShopAddressesController).
  def address
    @order = current_user.orders.find(params[:id])
    return redirect_to(order_path(@order), alert: ORDER_PAUSED) if @order.on_hold? # the service would allow it, but the page tells the buyer it can't be changed
    return redirect_to(order_path(@order), alert: "That order's address can't be changed any more.") unless @order.address_changeable?

    response.headers["Cache-Control"] = "no-store"
    @lookup = { purpose: "change", order_id: @order.id }
  end

  def update_address
    order = current_user.orders.find(params[:id])
    return redirect_to(order_path(order), alert: ORDER_PAUSED) if order.on_hold? # a form made before the hold says why it did nothing

    Orders::AttachAddress.replace!(order: order, by: current_user, address_id: text_param(:address_id))
    redirect_to order_path(order), notice: "Address updated."
  rescue Orders::AddressError => error
    redirect_to address_order_path(order), alert: error.message
  rescue Shop::Error => error
    redirect_to order_path(order), alert: error.message
  end

  # "Change choices": the same fieldsets as the item page, with what the order holds preselected and what the change would cost.
  def options
    @order = current_user.orders.includes(:current_option_selections).find(params[:id])
    picks = take_picks("order:#{@order.id}") # read first: whatever the answer, they are used up
    return redirect_to(order_path(@order), alert: option_change_refusal(@order)) unless buyer_can_change_options?(@order)

    @form = Shop::Options::Form.for_order(@order, picks: picks)
    return redirect_to(order_path(@order), alert: NO_OPTION_CHANGE) unless @form.offered?

    response.headers["Cache-Control"] = "no-store"
    @spendable = Coins::Balance.total(current_user) # the whole balance, as the item page does: the server says so if they can't spend yet
  end

  # Saves the choices through Orders::ChangeOptions. The form carries the revision it was made from and the total it showed, so a change made in
  # another tab (or by staff) or a price that moved is refused with nothing written; asking for what the order already holds is not an error.
  def update_options
    order = current_user.orders.find(params[:id])
    result = Orders::ChangeOptions.call(order: order, by: current_user, as: :buyer, options: params[:options],
                                        expected_revision: text_param(:expected_revision), expected_coins: text_param(:expected_coins).presence)
    redirect_to order_path(order), notice: options_notice(result)
  rescue Shop::OptionsChanged => error
    redirect_to options_order_path(order), alert: error.message # somebody changed it first: show what it holds now, not the stale picks
  rescue Shop::PriceChanged, Shop::OptionsError, Shop::InsufficientCoins => error # a moved price says so in the service's own words (Orders::ChangeOptions::PRICE_MOVED)
    hand_over_picks("order:#{order.id}", submitted_options)
    redirect_to options_order_path(order), alert: error.message
  rescue Orders::NotAllowed => error
    redirect_to order_path(order), alert: (order.reload.on_hold? ? ORDER_PAUSED : error.message) # a form made before the hold says why it did nothing
  rescue Shop::Error => error
    redirect_to order_path(order), alert: error.message
  end

  private

  # May this person still change the choices? The buyer only while the order is `requested` (a hold reads as Requested to them, but they can't act
  # on it), with the feature on and something to change. The service decides again under the lock.
  def buyer_can_change_options?(order)
    prize = order.prize
    Features.enabled?(:shop_options) && order.options_changeable_by?(:buyer) && prize.present? && (prize.options? || order.options?)
  end

  # Why the choices page was refused: the order is held (the buyer's page shows Requested, so it needs saying) or simply past changing.
  def option_change_refusal(order) = order.on_hold? ? ORDER_PAUSED : NO_OPTION_CHANGE

  # The picks the submitted form carries as a plain { group => option } hash, or {} when there are none or they are malformed (a made-up value is
  # never an error page here: Form re-checks every pick against the catalogue).
  def submitted_options
    Shop::Options.parse(params[:options])
  rescue Shop::OptionsMalformed
    {}
  end

  def options_notice(result)
    return "Nothing changed: those are the choices you already have." if result.outcome == :unchanged

    change = result.event.coins_change
    return "Choices updated." if change.zero?

    change.positive? ? "Choices updated. The extra #{helpers.coins_text(change)} came out of your coins." : "Choices updated. #{helpers.coins_text(-change)} came back to you."
  end

  # The price the confirm page showed (a plain whole number), or nil when the form did not send one.
  def expected_coins
    text = text_param(:expected_coins)
    Integer(text, 10) if text.match?(/\A\d{1,9}\z/)
  end

  def placed_notice(order, shipped)
    if shipped
      "Order placed: #{order.display_name}. We'll post it to the address you picked."
    else
      "Order placed: #{order.display_name}. The team will message you on Slack to arrange delivery."
    end
  end

  # Back to where the button was: the order's own page, or the list (the pop-up on the dashboard).
  def back_to(order)
    params[:from] == "order" ? order_path(order) : your_orders_path
  end

  # The request comes from inside the pop-up (its Turbo-Frame header names the "orders" frame), not a plain page.
  def orders_frame? = turbo_frame_request_id.to_s == FRAME_ID

  # The list as the pop-up's frame (orders/index, no layout), with the result of a cancel (`notice` or `alert`) at the top. No address is shown in the
  # list, only whether there is one, and no address row is even loaded (Order.for_buyer_list); it still stays out of every cache. The dashboard
  # fetches this in the background once it has loaded (modal_controller.js, preload), so it must stay a plain read: no write, no analytics event.
  def render_orders_frame(notice: nil, alert: nil, status: :ok)
    response.headers["Cache-Control"] = "no-store"
    @orders = current_user.orders.for_buyer_list.includes(:current_option_selections).newest_first.to_a
    @total = Coins::Balance.total(current_user)
    @held = Coins::Hold.summary(current_user)
    @notice = notice
    @alert = alert
    render :index, status: status
  end

  # Only plain strings are accepted (a nested or array param becomes "").
  def text_param(name) = params[name].is_a?(String) ? params[name] : ""
end
