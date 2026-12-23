# PATCH /shop/ship_to: the Armoury's "Ship to" dropdown (Shop::ShipTo). The browser sends an address id only; its country is read from the
# player's own stored list. Then back to the grid, which now shows the items that can be sent there.
class ShipToController < ApplicationController
  before_action :require_login, :require_onboarded

  def update
    if Shop::ShipTo.choose(session, current_user, params[:address_id])
      redirect_to shop_path, status: :see_other
    else
      redirect_to shop_path, alert: "That address couldn't be used. Pick one of your addresses again.", status: :see_other
    end
  end
end
