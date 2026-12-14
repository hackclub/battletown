module UnifiedYsws
  # What the READ-ONLY lookup (Airtable::Client#find_by_code_url with Airtable::UnifiedLookupConfig) found in the Unified YSWS DB's Approved Projects
  # table for one ship's code URL, as Save Point reads it (Ship::EarlierShip), sorted for the duplicate justification. Lives in memory for one ship:
  # nothing here is stored or logged (the emails it compares are other programs' data).
  #
  #   others     rows of the same code URL from other programs: named (program, date, hours) in the duplicate justification
  #   teammates  Battletown rows of the same code URL for another person (a teammate on the same repo), named without the person
  #
  # It is never used to recognise our own row: that is the exact "Battletown Ship ID" lookup in our own base (UnifiedYsws::Push).
  class Lookup
    Entry = Data.define(:record_id, :program_ids, :program_names, :approved_at, :hours, :email) do
      def inspect = "#<UnifiedYsws::Lookup::Entry #{record_id}>"
    end

    attr_reader :entries

    # Two emails are the same person's when both are present and equal, ignoring case. Compared in memory only, never kept or shown.
    def self.same_email?(one, other) = one.to_s.strip.present? && other.to_s.strip.present? && one.to_s.strip.casecmp?(other.to_s.strip)

    def initialize(records, ship:, key:, email:, config: Airtable::UnifiedLookupConfig.current)
      @ship = ship
      @email = email.to_s.strip
      @config = config
      @entries = key ? Array(records).filter_map { |record| entry(record, key) } : []
    end

    def others = entries.reject { |entry| ours?(entry) }

    def teammates = entries.select { |entry| ours?(entry) && entry.email.present? && !same_person?(entry) }

    def inspect = "#<UnifiedYsws::Lookup #{entries.size} rows>"

    private

    def ours?(entry) = entry.program_ids.include?(@config.program_record_id)

    def same_person?(entry) = self.class.same_email?(entry.email, @email)

    # Only rows whose code URL is exactly this one once normalised: FIND matched a substring, so "github.com/a/b" also found "github.com/a/bc".
    def entry(record, key)
      fields = record["fields"].to_h
      return unless CodeUrl.key(fields[@config.field(:code_url)]) == key

      Entry.new(
        record_id: record["id"],
        program_ids: Array(fields[@config.field(:program)]).map(&:to_s),
        program_names: Array(fields[@config.field(:program_name)]).flat_map { |name| name.to_s.split(",") }.map(&:strip).compact_blank,
        approved_at: fields[@config.field(:approved_at)].to_s.first(10).presence,
        hours: (Float(fields[@config.field(:hours)], exception: false) if fields[@config.field(:hours)]),
        email: Array(fields[@config.field(:email)]).first.to_s.strip.presence
      )
    end
  end
end
