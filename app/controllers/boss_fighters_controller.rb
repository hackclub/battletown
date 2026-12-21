# The live boss stage's data (GET /boss/fighters, signed in and onboarded; boss_fighters_controller.js polls it): who is fighting the
# boss in the last 24 hours, and the numbers and sentences the stage redraws (Bosses::Presenter#live_payload). Public bits only, see
# Bosses::Fighters. Per person (the viewer's own circle and total are in it), so it is private and revalidated by ETag (Rails's default
# "max-age=0, private, must-revalidate"): an unchanged stage is a bodyless 304. Rack::Attack limits it per signed-in person (config/initializers/rack_attack.rb).
class BossFightersController < ApplicationController
  before_action :require_login, :require_onboarded
  background_endpoint :show # polled every 30 s; see BackgroundRequests

  def show
    # `sticker` is the viewer's own free-sticker progress (Shop::StickerUnlock, nil once claimed), so the bar on the stage fills without a reload.
    payload = Bosses::Presenter.new(user: current_user).live_payload(crew_user_ids: helpers.crew_user_ids(current_user)).merge(sticker: Shop::StickerUnlock.new(current_user).live_payload)
    # `ship_event` is the viewer's own standing in the ship event (ShipEvents::Progress#live_payload), so the line in the Quests card moves after a ship without a reload.
    # Left out entirely while the `ship_event` flag is off or there is nothing to show.
    ship_event = ShipEvents::Progress.for(current_user)&.live_payload
    payload[:ship_event] = ship_event if ship_event
    render json: payload if stale?(etag: payload.to_json, public: false)
  end
end
