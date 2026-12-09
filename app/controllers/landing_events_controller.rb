# POST /landing/events: the landing page's JavaScript reports a call-to-action press (landing_cta_clicked) or a section scrolled into view
# (landing_scrolled_to). Only these two events and their one enum property are accepted; anything else is a 422 and nothing is stored. The
# values are checked again by config/analytics.yml. Bots, Do Not Track and the rest of the exclusions apply through track_event. No body in reply.
class LandingEventsController < ApplicationController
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
