# The free signup sticker: a confirmation page (with the address step when the sticker is posted) and the claim itself (one per
# person, no coins, allowed before identity is verified, but only after the first 15 coded minutes: Shop::StickerUnlock). Same address flow as any physical order, with the draft key "sticker".
class StickerClaimsController < ApplicationController
  before_action :require_login, :require_onboarded
  before_action :no_store

  def new
    @sticker = Prize.free_signup
    return redirect_to(shop_path, alert: Shop::ItemUnavailable.new.message) unless @sticker
    return redirect_to(your_orders_path, notice: "You already claimed your sticker.") if current_user.orders.exists?(kind: "signup_sticker")

    unlock = Shop::StickerUnlock.new(current_user)
    return redirect_to(dashboard_path, alert: unlock.message) unless unlock.unlocked?

    @lookup = { purpose: "sticker" }
    @total = Coins::Balance.total(current_user) # the coin tag of the page's top row (the Armoury's)
    @held = Coins::Hold.summary(current_user)
  end

  def create
    needs_address = Prize.free_signup&.requires_shipping? == true
    Shop::ClaimSticker.call(user: current_user, address_id: text_param(:address_id), address_required: needs_address)
    notice = needs_address ? "Sticker claimed. We'll post it to the address you picked." : "Sticker claimed. The team will message you on Slack to arrange delivery."
    redirect_to dashboard_path, notice: notice # back where they started: the pop-up and the sticker bar are gone, the toast says it worked
  rescue Shop::StickerLocked => error
    redirect_to dashboard_path, alert: error.message
  rescue Orders::AddressError => error
    redirect_to dashboard_path, alert: error.message # the dashboard pop-up is where it was claimed from; its address step starts fresh
  rescue Shop::Error => error
    redirect_to shop_path, alert: error.message
  end

  private

  def no_store
    response.headers["Cache-Control"] = "no-store"
  end

  # Only plain strings are accepted (a nested or array param becomes "").
  def text_param(name) = params[name].is_a?(String) ? params[name] : ""
end
