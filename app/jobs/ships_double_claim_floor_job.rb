# Right after a ship is sent for review (Ships::Submit, never inside its transaction): asks the Unified YSWS DB whether another program already counted the
# time and moves the hours of the person's waiting ships if so (Ships::DoubleClaimFloor). Safe to run twice; a Unified outage changes nothing and the review page
# tries again. A busy boss chain tries again a little later.
class ShipsDoubleClaimFloorJob < ApplicationJob
  queue_as :default
  RETRIES = 3

  def perform(ship_id)
    ship = Ship.find_by(id: ship_id)
    return unless ship

    result = Ships::DoubleClaimFloor.call(ship)
    self.class.set(wait: 30.seconds).perform_later(ship_id) if result.status == :busy && executions < RETRIES
  end
end
