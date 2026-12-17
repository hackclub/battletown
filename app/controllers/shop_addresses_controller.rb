# GET /shop/addresses: the address card of a checkout (the item page, the free sticker page, the buyer's "change address" page). Those pages
# only hold an empty lazy turbo-frame; this is what fills it, so Hack Club Auth is never called while a page is rendered (Turbo also
# prefetches item pages on hover). It returns the frame's content only, never a page, and never anything a cache may keep.
#
# What loads, and what each state says, is Orders::AddressOffers. The browser is shown address ids and text for its own person only; it
# posts an id back, which Orders::AttachAddress looks up in the offer stored here.
class ShopAddressesController < ApplicationController
  before_action :require_login, :require_onboarded
  before_action :no_store

  # The form each purpose's dropdown belongs to (its `form=` attribute): the select lives inside the frame, the form outside it.
  REDEEM_FORM = /\Ashop-redeem-[a-z0-9_-]{1,40}\z/
  REDEEM_FRAME = /\Aaddress-card-[a-z0-9_-]{1,40}\z/
  FORMS = { "checkout" => "order-form", "sticker" => "sticker-form", "event_sticker" => "event-sticker-form", "change" => "address-form", "browse" => "ship-to-form" }.freeze

  def show
    result = Orders::AddressOffers.call(user: current_user, params: params, refresh: params[:refresh] == "1")
    return head(:not_found) if result.state == :invalid

    context = result.context
    @state = result.state
    @addresses = result.addresses
    @skipped = result.skipped
    @select_form = FORMS.fetch(context.purpose)
    @redeem = %w[checkout sticker event_sticker].include?(context.purpose) && params[:form].to_s.match?(REDEEM_FORM) # the item pop-up's Redeem: its own form and frame, first address chosen
    @select_form = params[:form] if @redeem
    if context.purpose == "browse"
      @selected_id, @regrid = Shop::ShipTo.settle(session, @addresses) if @state == :ok
    else
      only_shippable(context)
      remembered = Shop::ShipTo.address_id(session) # the Armoury's "Ship to", when it is one this item can go to
      @selected_id = @addresses.find { |address| address.id == remembered }&.id || default_address_id(@addresses) ||
                     (@addresses.first&.id if @redeem) # the pop-up always starts on the first one (the primary one comes first)
    end
    @frame_id = if context.purpose == "browse" then "ship-to-card"
    elsif @redeem && params[:frame].to_s.match?(REDEEM_FRAME) then params[:frame]
    else "address-card"
    end
    @refreshed = params[:refresh] == "1"
    @again = frame_params(context).merge(refresh: 1)
    @again = @again.merge(form: params[:form], frame: @frame_id) if @redeem
    @return_to = return_path(context)
    # Always the HTML fragment, whatever Accept says (a fetch asking for JSON would otherwise be a missing-template 500).
    render formats: :html, layout: false
  end

  private

  # Only the addresses this item can be sent to are offered (Prize#ships_to?; the order is checked again by Orders::AttachAddress). When none
  # of the player's addresses qualify the card says so instead (:not_shippable), naming the countries.
  def only_shippable(context)
    prize = case context.purpose
    when "checkout" then Prize.find(context.item_key)
    when "sticker" then Prize.free_signup
    when "event_sticker" then Prize.find(context.item_key)
    else Prize.find(current_user.orders.find(context.order_id).prize_key)
    end
    return unless prize && @state == :ok

    allowed, @blocked = @addresses.partition { |address| prize.ships_to?(address.country) }
    @addresses = allowed
    @state = :not_shippable if allowed.empty?
  end

  # The address to start on: the one Hack Club Auth marks primary, else the only one there is. With several and none primary nothing is chosen
  # for them (they pick). It is only a starting point: the browser still posts an id, which Orders::AttachAddress checks against the offer.
  def default_address_id(addresses)
    (addresses.find(&:primary) || (addresses.first if addresses.one?))&.id
  end

  def frame_params(context)
    { purpose: context.purpose, item: (context.item_key if context.purpose == "checkout"), draft: (context.draft_key if context.purpose == "checkout"),
      order_id: context.order_id }.compact
  end

  # The page the player was on, for "Sign in again" to bring them back to (SignInReturn allows a plain path under /shop, no query).
  def return_path(context)
    case context.purpose
    when "checkout" then shop_item_path(context.item_key)
    when "browse" then shop_path
    when "event_sticker" then new_shop_event_sticker_path
    when "sticker" then (@redeem ? dashboard_path : new_shop_sticker_path) # from the dashboard pop-up the way back is the dashboard (its pop-up opens by itself)
    else address_order_path(context.order_id)
    end
  end

  def no_store
    response.headers["Cache-Control"] = "no-store"
  end
end
