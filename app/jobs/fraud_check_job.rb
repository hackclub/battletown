# Asks Fraudy about each of a ship's Hackatime projects that has no answer yet (Ships::FraudCheck.run), in the background. Never raises: a failure is
# one log line (no token, no response body), and the next look at the review page asks again.
#
# A Fraudy call can take minutes, and production's shared :async adapter has two threads for every small job (Slack DMs and the like), so this job class
# has an adapter of its own with a single thread: a slow check can wait behind another check, never in front of a DM. (A subclass's `queue_adapter=` is a
# class attribute, so it leaves ActiveJob::Base and every other job alone.) That thread can hold a database connection for the whole run, so
# config/database.yml counts it in every pool.
class FraudCheckJob < ApplicationJob
  queue_as :default

  self.queue_adapter = ActiveJob::QueueAdapters::AsyncAdapter.new(min_threads: 0, max_threads: 1) if Rails.env.production?

  def perform(ship_id)
    ship = Ship.find_by(id: ship_id)
    Ships::FraudCheck.run(ship) if ship
  rescue StandardError => error
    Rails.logger.warn("FraudCheckJob failed for ship #{ship_id} (#{error.class.name})")
  end
end
