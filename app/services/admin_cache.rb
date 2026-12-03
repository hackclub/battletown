# A short-lived cache for the staff-only aggregate numbers (/admin and /admin/metrics): counts and sums, never a name, email or id, where a few
# minutes old is fine. Without it every tab and every reload worked out the same all-time aggregates again, and with three Puma threads a handful
# of admin tabs held every thread (and the database) for many seconds while players waited.
#
#   entry = AdminCache.fetch("admin-metrics/v2/America/New_York/2026-12-02/900/900/60") { AdminMetrics.call }
#   entry.value, entry.computed_at   # the page says when the numbers were worked out
#
# Keys say what was worked out and for which date and settings, never anything about a person, and carry a version (v1): bump it when the
# shape of a cached value changes. Only one request in this process works out a missing entry at a time (a lock); a request that waited for it
# reads the entry the first one wrote instead of running the queries again. Things staff act on (ships waiting, orders requested) are never
# cached: they are cheap counts and must be current.
module AdminCache
  TTL = 5.minutes

  Entry = Data.define(:value, :computed_at)

  # A Monitor, not a Mutex: re-entrant, so a cached computation may itself read another cached one.
  LOCK = Monitor.new

  module_function

  def fetch(key, &block)
    Rails.cache.read(key) || LOCK.synchronize do
      Rails.cache.fetch(key, expires_in: TTL) { Entry.new(value: block.call, computed_at: Time.current.utc) }
    end
  end
end
