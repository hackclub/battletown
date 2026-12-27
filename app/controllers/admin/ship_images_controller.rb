module Admin
  # Staff removing a screenshot from a ship under review (flag `ship_screenshots`): the safety valve for an image that
  # should not be kept (someone's personal details, anything inappropriate). Removes the stored picture; the ship and its
  # decision are untouched. Never touches a draft (those are the teen's own). A picture kept in R2 has its
  # object queued for deletion in the same transaction (ImageStore.delete_rows); the audit row never carries a key.
  class ShipImagesController < BaseController
    before_action { require_feature!(:ship_screenshots) }

    # Adds a screenshot to a ship waiting for review (the Snapshot tab), into an empty slot. Staff changes are internal: the player's own view of
    # their screenshots stays as they submitted it.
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

    # Drag-and-drop on the Snapshot tab: `order` lists the current positions in the order they should now have (the first becomes position 1, the
    # primary screenshot). It must name exactly the positions the ship has. The unique position constraint is deferred for this one transaction, so
    # the swap can pass through two pictures sharing a position.
    def reorder
      ship = Ship.where(status: "submitted").find(params[:ship_id])
      return back(ship, alert: Ships::Approve::OWN_SHIP_MESSAGE) if ship.user_id == current_user.id
      return back(ship, alert: "Someone else is reviewing this ship right now, so nothing was changed.") if Ships::Claim.held_by_other?(ship, current_user)

      order = Array(params[:order]).map(&:to_i)
      ActiveRecord::Base.transaction do
        have = ShipImage.where(ship_id: ship.id, staff_removed: false).lock.pluck(:position).sort
        return back(ship, alert: "That order does not match the screenshots on this ship.") unless order.sort == have

        order.each_with_index { |position, index| ShipImage.where(ship_id: ship.id, position: position).update_all(staff_position: index + 1) }
        AdminAudit.record!(actor: current_user, action: "ship_screenshots_reordered", subject: ship, metadata: { ship_id: ship.id })
      end
      back(ship, notice: "Screenshots reordered.")
    end

    # Internal: a picture the player submitted is only hidden from the reviewers' copy (the player still sees theirs); one staff added is deleted.
    def destroy
      ship = Ship.where.not(status: "draft").find(params[:ship_id])
      removed = ActiveRecord::Base.transaction do
        image = ShipImage.where(ship_id: ship.id, position: params[:position], staff_removed: false).lock.first
        next 0 unless image

        if image.staff_added
          ImageStore.delete_rows(ShipImage.where(id: image.id))
        else
          image.update_columns(staff_removed: true, staff_position: nil)
        end
        AdminAudit.record!(actor: current_user, action: "ship_screenshot_removed", subject: ship, metadata: { ship_id: ship.id, position: params[:position].to_i })
        1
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
