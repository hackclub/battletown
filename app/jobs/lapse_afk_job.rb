# Runs AFK detection (Lapse::Afk) on one recording of a ship in review and stores what it found (ShipLapseSplit.save_afk), so the review page's request does
# not wait on ffmpeg reading a whole video (Thruster cuts a response at 30 s, and a long 1080p recording can take about that on the pod's 2 CPUs). The page asks
# Admin::ShipsController#lapse_afk again until the answer is stored, or `available: false`: a failed run leaves a short-lived marker, so the page stops asking
# and the same slow run is not started over and over.
#
# Solid Queue runs it (production's default adapter is the in-process async one, which a deploy restart loses work from; the Solid Queue workers run inside
# Puma, SOLID_QUEUE_IN_PUMA=1, queue `long` for the slow tasks). ffmpeg is the only heavy part and holds no database connection.
class LapseAfkJob < ApplicationJob
  queue_as :long

  self.queue_adapter = :solid_queue if Rails.env.production?

  PENDING_FOR = (Lapse::Afk::TIMEOUT + 60).seconds
  FAILED_FOR = 10.minutes

  def self.pending_key(ship_id, timelapse_id) = "lapse_afk:pending:#{ship_id}:#{timelapse_id}"
  def self.failed_key(ship_id, timelapse_id) = "lapse_afk:failed:#{ship_id}:#{timelapse_id}"

  def self.failed?(ship, timelapse_id) = Rails.cache.exist?(failed_key(ship.id, timelapse_id))

  # Starts the run unless one is already going or one just failed.
  def self.start(ship, timelapse_id, length)
    return false if failed?(ship, timelapse_id)
    return false unless Rails.cache.write(pending_key(ship.id, timelapse_id), true, expires_in: PENDING_FOR, unless_exist: true)

    perform_later(ship.id, timelapse_id.to_s, length.to_i)
    true
  end

  def perform(ship_id, timelapse_id, length)
    ship = Ship.find_by(id: ship_id)
    return unless ship

    url = Lapse.playback_url(ship.user, timelapse_id)
    found = url && length.positive? ? Lapse::Afk.intervals(url, length) : nil
    if found.nil?
      Rails.cache.write(self.class.failed_key(ship_id, timelapse_id), true, expires_in: FAILED_FOR)
    else
      ShipLapseSplit.save_afk(ship, timelapse_id: timelapse_id, length: length, intervals: found)
    end
  rescue StandardError => error
    Rails.cache.write(self.class.failed_key(ship_id, timelapse_id), true, expires_in: FAILED_FOR)
    Rails.logger.warn("LapseAfkJob failed for ship #{ship_id} (#{error.class.name})")
  ensure
    Rails.cache.delete(self.class.pending_key(ship_id, timelapse_id))
  end
end
