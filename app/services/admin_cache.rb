# The cache for the staff-only aggregate numbers on /admin: counts and sums, never a name, email or id, where a few minutes old is fine.
# Without it every tab and every reload worked out the same all-time aggregates again, and with three Puma threads a handful of admin tabs
# held every thread (and the database) for many seconds while players waited.
#
# Stale-while-revalidate. An entry is kept for KEEP but is only FRESH for TTL. A request that finds a fresh entry reads it. One that finds a stale
# entry still gets it at once and queues AdminCacheRefreshJob to work out the next one (at most one refresh in flight per key). Only a request
# that finds nothing at all (first load, or after KEEP) works the numbers out itself, under a lock of that key alone, so a slow section never
# holds up another section or another page. A scheduled `admin:warm` keeps the entries fresh so that nobody finds nothing.
#
#   entry = AdminCache.fetch(:overview_people, today: "2026-12-08")
#   entry.value, entry.computed_at   # the page says when the numbers were worked out
#
# A computation is registered by name (COMPUTATIONS) so the refresh job can run it from its name and params, which are plain strings and numbers.
# Keys say what was worked out and for which date and settings, never anything about a person, and carry a version: bump VERSION when the shape
# of a cached value changes. Things staff act on (ships waiting, orders requested) are never cached: they are cheap counts and must be current.
module AdminCache
  TTL = 5.minutes
  KEEP = 1.hour
  REFRESH_LOCK = 2.minutes
  VERSION = "v10".freeze

  Entry = Data.define(:value, :computed_at) do
    def fresh?(now = Time.current) = computed_at > now - TTL
  end

  # name => callable taking the params as keywords.
  COMPUTATIONS = {
    overview_hours: ->(today:) { AdminOverview.hours(today: Date.iso8601(today)) },
    overview_people: ->(today:) { AdminOverview.people(today: Date.iso8601(today)) },
    overview_pipeline: ->(today:, week: nil) { AdminOverview.pipeline(today: Date.iso8601(today), week: week) },
    overview_program: ->(today:) { AdminOverview.program(today: Date.iso8601(today)) },
    # /admin/messages: the three DM health numbers (Dms::Health). Counts only.
    dm_health: ->(today:) { Dms::Health.call(today: Date.iso8601(today)) },
    # /admin/nps: the survey rows as the Unified YSWS DB holds them (Nps::UnifiedStats). Not warmed by `admin:warm`: a stale entry is refreshed in the background.
    nps_unified: -> { Nps::UnifiedStats.read }
  }.freeze

  # One lock per key (re-entrant, so a computation may read another cached one), never one for everything.
  LOCKS = Concurrent::Map.new

  module_function

  def fetch(name, **params)
    key = key_for(name, params)
    entry = read(key)
    return entry if entry&.fresh?
    return refresh_later(name, params, key, entry) if entry

    compute(name, params, key)
  end

  # Works the entry out now and stores it: what the refresh job and `admin:warm` call, and what a request with nothing cached does.
  def compute(name, params, key = key_for(name, params))
    LOCKS.compute_if_absent(key) { Monitor.new }.synchronize do
      entry = read(key)
      # A request that waited for the lock reads the entry the first one wrote instead of running the queries again.
      return entry if entry&.fresh?

      entry = Entry.new(value: COMPUTATIONS.fetch(name.to_sym).call(**params.symbolize_keys.compact), computed_at: Time.current.utc)
      Rails.cache.write(key, entry, expires_in: KEEP)
      entry
    end
  ensure
    Rails.cache.delete("#{key}/refreshing")
  end

  def key_for(name, params)
    config = AdminMetrics::Config.current
    settings = [ config.dau_min_coded_seconds, config.dau_either_min_coded_seconds, Game::Config.current.quick_seconds ].join("/")
    "admin-cache/#{VERSION}/#{name}/#{AdminClock.zone_name}/#{params.compact.sort.map { |k, v| "#{k}=#{v}" }.join("/")}/#{settings}"
  end

  def read(key)
    entry = Rails.cache.read(key)
    entry if entry.is_a?(Entry)
  end

  def refresh_later(name, params, key, entry)
    AdminCacheRefreshJob.perform_later(name.to_s, params.stringify_keys) if Rails.cache.write("#{key}/refreshing", true, expires_in: REFRESH_LOCK, unless_exist: true)
    entry
  end
end
