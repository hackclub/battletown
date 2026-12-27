# POST /landing/events: the landing page's JavaScript reports a call-to-action press (landing_cta_clicked) or a section scrolled into view
# (landing_scrolled_to). Only these two events and their one enum property are accepted; anything else is a 422 and nothing is stored. The
# values are checked again by config/analytics.yml. Bots, Do Not Track and the rest of the exclusions apply through track_event. No body in reply.
class LandingEventsController < ApplicationController
  # The page is a cached, signed-out page: on iPhone Safari (restored tabs, back/forward cache) its csrf-token meta can be stale or gone, and
  # the beacon then failed the forgery check with a 422, so the event was lost. The action changes no user state: it adds one anonymous row
  # from a fixed list of names and enum values (validated below), and the session is only read to attach the event to the visit. A forged
  # post could at worst add a fake count, which any bot can already do. Forgery protection is therefore skipped for this action only.
  skip_forgery_protection only: :create

  PROPERTIES = { "landing_cta_clicked" => :cta, "landing_scrolled_to" => :section }.freeze

  def create
    name = params[:event].to_s
    prop = PROPERTIES[name]
    return head :unprocessable_entity unless prop && Analytics::Events.known?(name)

    track_event(name, prop => params[prop].to_s)
    head :no_content
  rescue Analytics::Events::Invalid
    head :unprocessable_entity
  end
end
