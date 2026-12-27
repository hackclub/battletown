# The ship event's limited sticker: a confirmation page (with the address step when the sticker is posted) and the claim itself, once it is earned
# (ShipEvents::Progress). Copies StickerClaimsController (the free signup sticker), page and all. A plain 404 while the `ship_event` flag is off for the person.
class EventStickerClaimsController < ApplicationController
  before_action :require_login, :require_onboarded
  before_action :require_flag
  before_action :no_store

  def new
    progress = ShipEvents::Progress.for(current_user)
    return redirect_to(dashboard_path, alert: "There is no sticker to claim right now.") unless progress
    return redirect_to(your_orders_path, notice: "You already claimed this sticker.") if progress.state == :claimed

    begin
      progress.require_earned!
    rescue Shop::Error => error
      return redirect_to(dashboard_path, alert: error.message)
    end

    @event = progress.event
    @sticker = progress.prize
    @lookup = { purpose: "event_sticker" }
    @total = Coins::Balance.total(current_user)
  end

  def create
    needs_address = ShipEvent.current&.prize&.requires_shipping? == true
    ShipEvents::Claim.call(user: current_user, address_id: text_param(:address_id), address_required: needs_address)
    notice = needs_address ? "Sticker claimed. We'll post it to the address you picked." : "Sticker claimed. The team will message you on Slack to arrange delivery."
    redirect_to dashboard_path, notice: notice
  rescue ShipEvents::NotEarned => error
    redirect_to dashboard_path, alert: error.message
  rescue Orders::AddressError => error
    redirect_to dashboard_path, alert: error.message
  rescue Shop::Error => error
    redirect_to dashboard_path, alert: error.message
  end

  private

  def require_flag = (raise ActionController::RoutingError, "Not Found" unless Features.enabled?(:ship_event, current_user))

  def no_store
    response.headers["Cache-Control"] = "no-store"
  end

  # Only plain strings are accepted (a nested or array param becomes "").
  def text_param(name) = params[name].is_a?(String) ? params[name] : ""
end
