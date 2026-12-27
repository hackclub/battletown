module Game
  # The event calendar: weeks run Friday to Thursday from `weeks.starts_on` in config/game.yml (week 1). Plain date arithmetic, nothing stored,
  # and independent of any boss: quests, the merch track, Plinko, the admin metrics and the cohorts all read it, and the boss chain reads
  # it for the previous week's shipped hours.
  #
  # Weeks are Dates, not instants, and time zones are NOT merged here: quests, merch and Plinko keep passing the player's local today, the
  # admin reports pass the Eastern today (AdminClock), so their weeks are Friday to Thursday of Eastern dates. Only `Week#window` is an instant (UTC), and only the boss multiplier uses it.
  #
  # `for` works for ANY date, including before the event (numbers 0 and below), so reports and cohorts of early testers keep their Friday
  # buckets. What may only exist from the event on (a quest, a merch item) asks `starting`, which is nil before it.
  module Weeks
    START_WDAY = 5 # Friday, as Date#wday
    # A week has started once its first day has begun in the earliest time zone on Earth (UTC+14), so a quest can never change once anybody
    # could already be working toward it.
    EARLIEST_ZONE = "Pacific/Kiritimati".freeze

    # The first Friday of the event, checked once. Read through `Weeks::Config.current`; tests build a variant with `with(...)`.
    Config = Data.define(:starts_on) do
      def self.current
        @current ||= from_hash(Rails.application.config_for(:game).fetch(:weeks))
      end

      def self.reset! = @current = nil

      def self.from_hash(hash)
        value = hash.fetch(:starts_on)
        date = value.is_a?(Date) ? value : Date.iso8601(value.to_s)
        raise ArgumentError, "game.yml: weeks.starts_on #{value.inspect} must be a Friday" unless date.wday == START_WDAY

        new(starts_on: date)
      rescue Date::Error
        raise ArgumentError, "game.yml: weeks.starts_on #{value.inspect} must be a date like 2026-11-13"
      end
    end

    # One week. `number` is 1 for the event's first week and 0 and below before it.
    Week = Data.define(:number, :starts_on) do
      def ends_on = starts_on + 6

      def range = starts_on..ends_on

      def include?(date) = range.cover?(date)

      def previous = Weeks.week_starting(starts_on - 7)

      def next = Weeks.week_starting(starts_on + 7)

      # The week as instants (UTC): from its Friday 00:00 up to, not including, the next Friday 00:00.
      def window = starts_on.in_time_zone("UTC")...(starts_on + 7).in_time_zone("UTC")
    end

    class << self
      def event_start = Config.current.starts_on

      # The week holding the date (a Date or anything with #to_date), whatever the date.
      def for(date)
        date = date.to_date
        week_starting(date - ((date.wday - START_WDAY) % 7))
      end

      # The week that starts on this date; nil unless the date is a Friday on or after the event's first day.
      def starting(date)
        date = date&.to_date
        return unless date&.wday == START_WDAY && date >= event_start

        week_starting(date)
      end

      def current(today) = self.for(today)

      # The last `count` weeks up to and including the one holding `today`, oldest first. Not clipped to the event start.
      def recent(count, today:)
        current_week = current(today)
        (0...count).map { |back| week_starting(current_week.starts_on - (7 * back)) }.reverse
      end

      # `count` weeks starting with the one holding `from` (itself included), oldest first, never before the event's first week.
      def upcoming(count, from:)
        first = self.for(from)
        first = week_starting(event_start) if first.starts_on < event_start
        (0...count).map { |ahead| week_starting(first.starts_on + (7 * ahead)) }
      end

      # The Friday-to-Thursday dates of the week holding the date.
      def range_for(date) = self.for(date).range

      # Whether the week's first day has begun anywhere on Earth. Takes a Week (or anything with `starts_on`) and an instant.
      def started?(week, positional_now = nil, now: positional_now || Time.current)
        now.in_time_zone(EARLIEST_ZONE).to_date >= week.starts_on
      end

      # SQL for the Friday that starts the week holding a date or timestamp column (UTC date for a timestamp): the same arithmetic as
      # `for`, for grouping in the database. Postgres' DOW runs Sunday 0 to Saturday 6, so the days since Friday are (dow + 2) % 7.
      def sql_week_start(column)
        raise ArgumentError, "not a column name: #{column.inspect}" unless column.to_s.match?(/\A[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*)?\z/)

        "(#{column}::date - ((EXTRACT(DOW FROM #{column})::int + 2) % 7))"
      end

      # The week that starts on a Friday (not checked here: callers get it from a Date they already aligned).
      def week_starting(friday) = Week.new(number: ((friday - event_start).to_i / 7) + 1, starts_on: friday)
    end
  end
end
