# The day the staff numbers run on: midnight to midnight in `admin.dau_time_zone` (config/game.yml, America/New_York, so EST or EDT; a day is
# 23 hours on the spring daylight saving change and 25 on the autumn one). One definition, read by everything that says "today", "yesterday",
# "the last N days" or "this week" on /admin, /admin/metrics and /admin/analytics, by the signups per day, and by the hourly snapshot.
#
#   AdminClock.today                     # the Eastern date now
#   AdminClock.window(date)              # that date as instants: its midnight up to, not including, the next one
#   AdminClock.sql_date("users.created_at")  # the same date for a timestamp column, worked out in PostgreSQL
#
# What it does NOT move: the hours ledger (hour_entries.local_date) and the days of presence (analytics_site_days.day) are each person's own
# calendar date, frozen when written, and keep no time of day, so they cannot be cut at Eastern midnight. A person's day still counts on the
# date it is labelled with; "today" being the Eastern date decides only which of those dates are shown. AdminMetrics explains the rule.
#
# Weeks stay the event weeks (Game::Weeks, Friday to Thursday) of these Eastern dates.
module AdminClock
  module_function

  def config = AdminMetrics::Config.current

  # ActiveSupport::TimeZone for the setting.
  def zone = config.time_zone

  # The IANA name (also what PostgreSQL is given), for cache keys.
  def zone_name = config.dau_time_zone

  # "Eastern Time" for America/New_York (the Rails name without "(US & Canada)"); the IANA name for a zone Rails has no name for.
  def label
    name = ActiveSupport::TimeZone::MAPPING.key(zone_name)
    name ? name.delete_suffix(" (US & Canada)") : zone_name
  end

  def today(now = Time.current) = now.in_time_zone(zone).to_date

  # The instant a date begins (local midnight; America/New_York changes its clocks at 2 a.m., so midnight always exists).
  def midnight(date) = zone.local(date.year, date.month, date.day)

  def window(date) = midnight(date)...midnight(date + 1)

  # A time of day as staff read it: "14:05 EST".
  def time(instant) = instant.in_time_zone(zone).strftime("%H:%M %Z")

  # SQL for the date of a `timestamp without time zone` column (Rails stores them in UTC) in this zone: read the value as UTC, then as local
  # time here. Plain SQL on the column, no per-row Ruby. The zone name is checked at boot against the IANA list and quoted anyway.
  def sql_date(column)
    raise ArgumentError, "not a column name: #{column.inspect}" unless column.to_s.match?(/\A[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*)?\z/)

    "CAST((#{column} AT TIME ZONE 'UTC') AT TIME ZONE #{ActiveRecord::Base.connection.quote(zone_name)} AS date)"
  end
end
