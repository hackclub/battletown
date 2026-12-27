# Credits one player's recent Hackatime time in the background (Hackatime::SyncNow queues it from a dashboard visit), so no page waits for Hackatime.
# Same crediting as the cron's `hackatime:sync` (Hours::Sync only credits differences, so overlapping runs are harmless). Never raises: a
# rejected token, a rate limit or an outage just leaves the next run (a later visit, or the cron) to try again.
class HackatimeSyncJob < ApplicationJob
  queue_as :default

  # A dashboard request also passes when it was made (epoch seconds) and how (Hackatime::SyncNow.later), and then one line says how long the
  # hours took to arrive and whether they changed, i.e. whether the page shown was out of date (docs/dashboard-measurement.md). Jobs queued
  # with the player's id alone log nothing.
  def perform(user_id, requested_at = nil, via = nil)
    @requested_at, @via = requested_at, via
    user = User.find_by(id: user_id)
    return report("not_run") unless user && Hackatime.source_name == "http"

    today = Hours::Days.today(user.time_zone)
    started = Time.current
    summary = Hours::Sync.call(user, source: Hackatime::HttpSource.new, from: today - (Hackatime::SyncNow::DAYS - 1), to: today)
    report("success", changed: summary.credited_seconds.positive?)
    Projects::AutoSwitch.safely(user, since: started) # the project they started coding on becomes the active one
    Dms::AfterSync.call(user)
  rescue Hackatime::Client::Error => error
    Rails.logger.info("HackatimeSyncJob skipped (#{error.class} #{error.code})")
    report("skipped", error: error.class.name.demodulize, code: error.code)
  rescue StandardError => error
    Rails.logger.warn("HackatimeSyncJob failed (#{error.class})")
    report("failed", error: error.class.name)
  end

  private

  # At most one line per run: a failure after the hours were credited is not a second answer about freshness. `changed` is "unknown" when the
  # sync did not finish.
  def report(outcome, changed: "unknown", error: nil, code: nil)
    return if @requested_at.nil? || @reported

    @reported = true
    elapsed = format("%.3f", Time.current.to_f - @requested_at)
    fields = { via: @via, elapsed: elapsed, outcome: outcome, changed: changed, error: error, code: code.to_s.gsub(/\s+/, "_").presence }
    Rails.logger.info("hackatime_freshness #{fields.compact.map { |key, value| "#{key}=#{value}" }.join(" ")}")
  end
end
