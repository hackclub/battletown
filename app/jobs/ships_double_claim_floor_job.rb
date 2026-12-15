# Right after a ship is sent for review (Ships::Submit, never inside its transaction): asks the Unified YSWS DB whether another program already counted the
# time and moves the ship's hours if so (Ships::DoubleClaimFloor). Safe to run twice; a Unified outage changes nothing and the review page tries again.
class ShipsDoubleClaimFloorJob < ApplicationJob
  queue_as :default

  def perform(ship_id)
    ship = Ship.find_by(id: ship_id)
    Ships::DoubleClaimFloor.call(ship) if ship
  end
end
