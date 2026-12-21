# Credits one player's recent Hackatime time in the background (Hackatime::SyncNow queues it from a dashboard visit), so no page waits for Hackatime.
# Same crediting as the cron's `hackatime:sync` (Hours::Sync only credits differences, so overlapping runs are harmless). Never raises: a
# rejected token, a rate limit or an outage just leaves the next run (a later visit, or the cron) to try again.
class HackatimeSyncJob < ApplicationJob
  queue_as :default

  def perform(user_id)
    user = User.find_by(id: user_id)
    return unless user && Hackatime.source_name == "http"

    today = Hours::Days.today(user.time_zone)
    started = Time.current
    Hours::Sync.call(user, source: Hackatime::HttpSource.new, from: today - (Hackatime::SyncNow::DAYS - 1), to: today)
    Projects::AutoSwitch.safely(user, since: started) # the project they started coding on becomes the active one
    Dms::AfterSync.call(user)
  rescue Hackatime::Client::Error => error
    Rails.logger.info("HackatimeSyncJob skipped (#{error.class} #{error.code})")
  rescue StandardError => error
    Rails.logger.warn("HackatimeSyncJob failed (#{error.class})")
  end
end
