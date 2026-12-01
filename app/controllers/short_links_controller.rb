# GET /<slug>: a staff-made short link. Redirects (302) to its page with the utm_* tags; the landing page records the visit like any
# hand-written UTM address. The route only matches an existing active link (config/routes.rb), so an unknown or inactive slug never
# gets here and falls through to the referral route and then the normal 404.
class ShortLinksController < ApplicationController
  def show
    link = ShortLink.active_for(params[:slug])
    raise ActionController::RoutingError, "Not Found" unless link

    link.record_click! unless Analytics::RequestInfo.new(request).ignorable?
    redirect_to link.redirect_path, status: :found
  end
end
