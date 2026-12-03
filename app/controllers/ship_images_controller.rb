# Serves one ship screenshot (flag `ship_screenshots`; with it off the route does not exist and this answers 404 too).
# Only the ship's owner and staff can see it: everyone else, signed out included, gets the plain 404 an unknown path
# gets (nothing says that a picture exists). Staff see the same ships the review queue lists, so a draft stays private to
# its owner. The image is never cached, never sniffed into another type and never allowed to run anything.
#
# The bytes are the row's own copy: the private R2 bucket when the row has an object key, else the bytea column (ServesStoredImages). They are read
# only AFTER the access check, so a stranger's request never touches R2; if R2 cannot answer, the owner or reviewer gets a bare 503 with Retry-After
# (never a 404, never another picture). There is no ETag (there never was: the picture is `no-store`), so every view is a read.
class ShipImagesController < ApplicationController
  include ServesStoredImages

  before_action { require_feature!(:ship_screenshots) }
  before_action :set_ship

  def show
    image = ShipImage.without_content.find_by!(ship_id: @ship.id, position: params[:position])
    bytes = stored_image_bytes(ImageStore::Slots::SHIP, image)
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = "sandbox"
    send_data bytes, type: ShipImage::CONTENT_TYPE, disposition: "inline"
  end

  private

  def not_found = raise(ActionController::RoutingError, "Not Found")

  def set_ship
    not_found unless signed_in?
    @ship = Ship.find_by(id: params[:ship_id])
    not_found unless @ship && (@ship.user_id == current_user.id || (current_user.admin? && !@ship.status_draft?))
  end
end
