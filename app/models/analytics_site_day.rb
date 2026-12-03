# Presence without a path or a time of day: one row per person per local day they used the site (the day by their own time zone, UTC when
# blank). Written at most once per person per day, by the controller concern; ON DELETE CASCADE from users. Deliberately the person's own date and
# not the Eastern date the staff numbers run on (AdminClock): the hours ledger can only keep the person's own date, and the daily active people
# join the two per person and date (AdminMetrics), so both must mean the same day.
class AnalyticsSiteDay < ApplicationRecord
  belongs_to :user

  # Records today for this person (idempotent). A cache guard keeps it to one cache read per request after the first of the day, and this
  # process remembers the days it has already seen (ProcessCache: a flag, nothing anyone is shown), so after that it costs no query at all.
  def self.touch(user)
    day = local_day(user)
    key = "analytics/site_day/#{user.id}/#{day}"
    return if ProcessCache.exist?(key)

    Rails.cache.fetch(key, expires_in: 2.days) do
      insert_all([ { user_id: user.id, day: day } ], unique_by: %i[user_id day])
      true
    end
    ProcessCache.write(key, true, expires_in: 2.days)
    nil
  end

  def self.local_day(user)
    (ActiveSupport::TimeZone[user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]).today
  end
end
