# The shop grid and the confirmation page for one item. Anyone signed in can browse and open an item; only placing the order
# (Orders::Place -> Shop::Purchase) is locked until `User#can_spend_coins?` (identity verified with Hack Club, plus eligibility
# while the `eligibility_gate` flag is on; Shop::Spendable). The free signup sticker is separate (StickerClaimsController). Nothing here blocks coding.
class ShopController < ApplicationController
  include PickedOptions

  before_action :require_login, :require_onboarded

  # "Set as goal" in an item's pop-up: the same save as the onboarding prize step (the User validations decide what is pickable), but a
  # player who has finished goes back to the dashboard (where the notice shows) instead of into onboarding.
  def goal
    prize = Prize.find(params[:prize_key].to_s)
    if prize && current_user.update(prize_key: prize.key)
      redirect_to dashboard_path, notice: "#{prize.name} is your goal now."
    else
      redirect_to shop_path, alert: "That item can't be your goal."
    end
  end

  # The grid shows what can be sent to the "Ship to" country (Shop::ShipTo; everything until one is known), and says how much is left out.
  def index
    @country = Shop::ShipTo.country(session)
    all = Prize.paid # in the order staff set at /admin/shop
    @prizes = all.select { |prize| prize.ships_to?(@country) }
    @hidden_count = all.size - @prizes.size
    @total = Coins::Balance.total(current_user)
    track_event(:shop_viewed)
  end

  # "Get this": shows the price and the balance afterwards. The idempotency key is made here, once per page view, and
  # travels in a hidden field, so pressing the button twice (or reloading the POST) can only ever make one order.
  #
  # A physical item also asks where to send it (the "address step": a lazy frame that loads the person's Hack Club Auth addresses into a
  # dropdown, ShopAddressesController). The key is in the page's frame address, so the page, the address offer and the order all share one
  # key; a rejected order sends it back as `draft`. A draft that already made an order opens that order instead (back button, refresh).
  def show
    prize = Prize.find(params[:key])
    raise ActionController::RoutingError, "Not Found" if prize.nil? || prize.free_signup?
    return redirect_to(shop_path, alert: Shop::ItemUnavailable.new.message) unless prize.active?

    @prize = prize
    track_event(:shop_item_viewed, item_key: prize.key)
    @spend_state = current_user.spend_state
    @locked = @spend_state != :ready
    @spendable = Coins::Balance.total(current_user) # the whole balance: the lock only bites when the order is placed
    return redirect_to(shop_path, alert: Shop::InsufficientCoins.new.message) if @spendable < @prize.coins

    @options_form = option_form(prize)
    # The price the page opens at: the base, plus the choices already picked (a rejected order brings them back).
    @order_total = @options_form&.total || @prize.coins
    @balance_after = @spendable - @order_total
    @idempotency_key = draft_key
    existing = current_user.orders.find_by(idempotency_key: @idempotency_key)
    return redirect_to(order_path(existing)) if existing

    load_address_step(prize) if prize.requires_shipping?
  end

  private

  # The item's choices (colour, size) with the picks a refused order left in the session for this item (PickedOptions), or nil for an item that
  # offers none. Nothing in the address is read: a query string never preselects anything. The picks only save the person a click, and Form
  # re-checks every one against the live catalogue, so a stale or made-up one is dropped.
  def option_form(prize)
    picks = take_picks("item:#{prize.key}") # taken even when the item has no choices any more: they are used up
    return nil unless prize.options?

    Shop::Options::Form.for_item(prize, picks: picks)
  end

  # The draft key a rejected order sends back when it is a well-formed one, else a fresh random key.
  def draft_key
    draft = params[:draft]
    draft.is_a?(String) && draft.match?(Orders::AddressOffers::DRAFT_FORMAT) ? draft : SecureRandom.hex(16)
  end

  # What the address step needs: the frame's address. The list itself is loaded by that frame, never here. The page is never cached anywhere.
  def load_address_step(prize)
    response.headers["Cache-Control"] = "no-store"
    @lookup = { purpose: "checkout", item: prize.key, draft: @idempotency_key }
  end
end
