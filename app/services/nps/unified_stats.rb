module Nps
  # The survey's numbers as the Unified YSWS Projects DB holds them (/admin/nps reads these, so the page agrees with the base). One read of every
  # row of the NPS table linked to the Battletown program (Airtable::Client#list_nps_rows), kept in memory as a Snapshot: a score, a stand-in for
  # the person and the time of the answer. Never an answer's text, and never an email: `person` is a short hash of the lowercased address, only
  # there to count a person once in the "latest answer per person" view. The Snapshot is what AdminCache keeps (a few minutes old is fine, and a
  # failed read serves the old one), so nothing here ever blocks a page on Airtable for long.
  #
  # The maths is Nps::Stats'. A row with no score is not an answer: it is counted apart (`unscored`), because Unified's own category formula
  # reads a blank score as 0 and counts such a row as a detractor, so Unified's headline can sit lower than this page until those rows are gone.
  module UnifiedStats
    Entry = Data.define(:score, :person, :at)

    Snapshot = Data.define(:entries, :unscored, :more) do
      def overall = Stats.tally(entries.map(&:score))

      def recent(now: Time.current, days: Stats::RECENT_DAYS) = Stats.tally(entries.select { |entry| entry.at >= now - days.days }.map(&:score))

      # One score per person: their newest answer in the last LATEST_DAYS days.
      def latest_per_person(now: Time.current, days: Stats::LATEST_DAYS)
        entries.select { |entry| entry.at >= now - days.days }.group_by(&:person).values.map { |own| own.max_by(&:at).score }
      end

      # One Stats::Day per UTC date for the last TREND_DAYS days, newest last, empty days included.
      def trend(now: Time.current)
        today = now.utc.to_date
        from = today - (Stats::TREND_DAYS - 1)
        by_day = entries.select { |entry| entry.at.utc.to_date >= from }.group_by { |entry| entry.at.utc.to_date }
        (from..today).map { |date| Stats::Day.new(date: date, tally: Stats.tally((by_day[date] || []).map(&:score))) }
      end
    end

    module_function

    # Reads the table now. Raises Airtable::Error (no token, refused, unreachable...); AdminCache decides what a failure shows.
    def read(client: nil, config: Airtable::Config.current)
      rows = (client || Airtable::Client.new(config: config)).list_nps_rows
      entries = rows.filter_map { |row| entry(row, config) }
      Snapshot.new(entries: entries.select(&:score).freeze, unscored: entries.count { |entry| entry.score.nil? }, more: rows.more.present?)
    end

    # A row as an Entry, or nil when it has no time at all (never so in practice: Airtable always sends createdTime).
    def entry(row, config)
      fields = row.fetch("fields")
      score = fields[config.field(:score)]
      at = time(fields[config.field(:answered_at)]) || time(row["createdTime"])
      return unless at

      Entry.new(score: (score.to_i if score.is_a?(Numeric)), person: person(fields[config.field(:email)], row.fetch("id")), at: at)
    end
    private_class_method :entry

    def time(value)
      Time.iso8601(value.to_s) if value.present?
    rescue ArgumentError
      nil
    end
    private_class_method :time

    # The same person writes the same address; a row with none stands alone.
    def person(email, row_id)
      address = email.to_s.strip.downcase
      address.empty? ? "row:#{row_id}" : Digest::SHA256.hexdigest(address).first(16)
    end
    private_class_method :person
  end
end
