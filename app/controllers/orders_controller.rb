# A person's own orders: list, one order's page, place (Orders::Place -> Shop::Purchase, behind the waiting-orders cap) and
# cancel (Orders::Cancel, only while requested). Every lookup goes through current_user.orders, so someone else's order id is
# a plain 404. The buyer sees plain status words and dates only: a hold reads as "Requested", and staff notes, reason codes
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
  ORDER_PAUSED = "We're looking at this order, so it can't be changed or cancelled right now. We'll be in touch.".freeze

  include PickedOptions

  before_action :require_login, :require_onboarded
  helper_method :buyer_can_change_options?

  def index
    @orders = current_user.orders.includes(:address, :current_option_selections).newest_first.to_a
    @total = Coins::Balance.total(current_user)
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
    redirect_to back_to(order), notice: order.coins.positive? ? "Order cancelled. Your coins are back." : "Order cancelled."
  rescue Shop::Error => error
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

  # Back to the page the button was on: the order's own page or the list.
  def back_to(order)
    params[:from] == "order" ? order_path(order) : orders_path
  end

  # Only plain strings are accepted (a nested or array param becomes "").
  def text_param(name) = params[name].is_a?(String) ? params[name] : ""
end
