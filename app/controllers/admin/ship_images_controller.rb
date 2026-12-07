module Admin
  # Staff removing a screenshot from a ship under review (flag `ship_screenshots`): the safety valve for an image that
  # should not be kept (someone's personal details, anything inappropriate). Removes the stored picture; the ship and its
  # decision are untouched. Staff add or replace them in `create`. Never touches a draft (those are the teen's own). A picture kept in R2 has its
  # object queued for deletion in the same transaction (ImageStore.delete_rows); the audit row never carries a key.
  class ShipImagesController < BaseController
    before_action { require_feature!(:ship_screenshots) }

    # Adds or replaces screenshots on a ship waiting for review (the Snapshot tab). The picture is kept without the player's Hack Club consent
    # (only the player can give it), so a replaced first screenshot is no longer pushed to Unified until the player agrees again.
    def create
      ship = Ship.where(status: "submitted").find(params[:ship_id])
      return back(ship, alert: Ships::Approve::OWN_SHIP_MESSAGE) if ship.user_id == current_user.id
      return back(ship, alert: "Someone else is reviewing this ship right now, so nothing was changed.") if Ships::Claim.held_by_other?(ship, current_user)

      plan = ShipImages::Plan.build(params: params[:images], ship: ship, staff_edit: true)
      return back(ship, alert: plan.errors.first) if plan.errors?
      return back(ship, alert: "Choose a picture first.") unless plan.changes?

      plan.stage!(actor: current_user)
      return back(ship, alert: plan.errors.first) if plan.errors?

      done = Ship.transaction do
        ship.lock!
        next false unless ship.status_submitted?

        plan.commit!(ship)
        AdminAudit.record!(actor: current_user, action: "ship_screenshot_changed", subject: ship, metadata: { ship_id: ship.id })
        true
      end
      back(ship, **(done ? { notice: "Screenshot saved." } : { alert: "This ship was reviewed meanwhile, so nothing was changed." }))
    ensure
      plan&.finish!
    end

    def destroy
      ship = Ship.where.not(status: "draft").find(params[:ship_id])
      removed = ActiveRecord::Base.transaction do
        ImageStore.delete_rows(ShipImage.where(ship_id: ship.id, position: params[:position])).tap do |count|
          AdminAudit.record!(actor: current_user, action: "ship_screenshot_removed", subject: ship, metadata: { ship_id: ship.id, position: params[:position].to_i }) if count.positive?
        end
      end
      redirect_to admin_ship_path(ship), notice: (removed.positive? ? "Screenshot removed." : "That screenshot was already gone."), status: :see_other
    end

    private

    # The Snapshot tab uploads with fetch (Accept: application/json) and wants the outcome, not a redirect.
    def back(ship, **flash)
      return render(json: { error: flash[:alert] }, status: :unprocessable_content) if request.format.json? && flash[:alert]
      return render(json: { ok: true }) if request.format.json?

      redirect_to(admin_ship_path(ship), status: :see_other, **flash)
    end
  end
end
