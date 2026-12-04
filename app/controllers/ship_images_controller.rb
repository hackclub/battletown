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

  # The owner adds screenshots to their ship while it waits for review, into empty slots only (ShipImages::Plan `additions_only`). Only while
  # the Unified YSWS push is on, whose rows need a screenshot the player agreed may go to Hack Club: the form shows the notice with its version,
  # and the picture is stamped with consent only when that version comes back. Anyone else, another state or the flag off: the plain 404.
  def create
    not_found unless @ship.user_id == current_user.id && @ship.status_submitted? && Features.enabled?(:unified_airtable)

    # Consent only with proof the notice was on the page that sent this (UnifiedYsws::Consent); without it the picture is kept and never shared.
    consent = UnifiedYsws::Consent.given?(params)
    plan = ShipImages::Plan.build(params: params[:images], ship: @ship, hack_club_consent: consent, additions_only: true)
    return back_to_ship(alert: plan.errors.first) if plan.errors?
    return back_to_ship(alert: "Choose a picture to add.") unless plan.changes?

    plan.stage!(actor: current_user)
    return back_to_ship(alert: plan.errors.first) if plan.errors?

    added = Ship.transaction do
      # Lock order: the user, then the ship (Ships::Approve). A ship decided meanwhile gets nothing.
      User.lock.find(@ship.user_id)
      @ship.lock!
      next false unless @ship.status_submitted?

      plan.commit!(@ship)
      true
    end
    return back_to_ship(alert: "This ship has been reviewed already, so it can't get new screenshots.") unless added

    back_to_ship(**(consent ? { notice: "Screenshot added." } : { alert: "Screenshot added. #{UnifiedYsws::Consent.unshared_note(@ship.reload)}" }))
  ensure
    plan&.finish!
  end

  private

  def back_to_ship(**flash) = redirect_to(ship_path(@ship), status: :see_other, **flash)

  def not_found = raise(ActionController::RoutingError, "Not Found")

  def set_ship
    not_found unless signed_in?
    @ship = Ship.find_by(id: params[:ship_id])
    not_found unless @ship && (@ship.user_id == current_user.id || (current_user.admin? && !@ship.status_draft?))
  end
end
