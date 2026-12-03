module Admin
  # Staff removing a screenshot from a ship under review (flag `ship_screenshots`): the safety valve for an image that
  # should not be kept (someone's personal details, anything inappropriate). Removes the stored picture; the ship and its
  # decision are untouched. Staff cannot add or replace images. Never touches a draft (those are the teen's own). A picture kept in R2 has its
  # object queued for deletion in the same transaction (ImageStore.delete_rows); the audit row never carries a key.
  class ShipImagesController < BaseController
    before_action { require_feature!(:ship_screenshots) }

    def destroy
      ship = Ship.where.not(status: "draft").find(params[:ship_id])
      removed = ActiveRecord::Base.transaction do
        ImageStore.delete_rows(ShipImage.where(ship_id: ship.id, position: params[:position])).tap do |count|
          AdminAudit.record!(actor: current_user, action: "ship_screenshot_removed", subject: ship, metadata: { ship_id: ship.id, position: params[:position].to_i }) if count.positive?
        end
      end
      redirect_to admin_ship_path(ship), notice: (removed.positive? ? "Screenshot removed." : "That screenshot was already gone."), status: :see_other
    end
  end
end
