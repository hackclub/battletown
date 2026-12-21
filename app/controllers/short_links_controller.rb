# GET /<slug>: a staff-made short link. It starts (or finds) the visit itself, with the link's utm_* tags (Analytics::RequestInfo reads them
# from this request, and the Analytics::Controller after_action opens the visit on the redirect), then redirects (302) to the clean destination
# path with no query string. The address bar never shows the tags. The route only matches an existing active link (config/routes.rb), so an
# unknown or inactive slug never gets here and falls through to the referral route and then the normal 404.
class ShortLinksController < ApplicationController
  def show
    link = ShortLink.active_for(params[:slug])
    raise ActionController::RoutingError, "Not Found" unless link

    link.record_click! unless Analytics::RequestInfo.new(request).ignorable?
    redirect_to link.destination_path, status: :found
  end
end
