# The ticks on the dashboard's "Changes from your reviewer" list (dashboard/_changes_todos): each tick saves as it is made. The owner's ship that needs
# changes only; anything else is the plain 404. The ticks are a reminder: the ship form asks for every box again (ShipsController).
class ShipTodosController < ApplicationController
  def update
    ship = current_user.ships.find_by(id: params[:ship_id], status: "changes_needed") or return not_found
    count = Ships::ReviewerNotes.for(ship).checks.size
    done = Array(params[:done]).grep(String).filter_map { |value| Integer(value, exception: false) }.select { |index| index.between?(0, count - 1) }.uniq.sort
    ship.update_columns(todos_done: done)
    head :no_content
  end

  private

  def not_found = raise(ActionController::RoutingError, "Not Found")
end
