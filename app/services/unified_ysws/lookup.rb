module UnifiedYsws
  # What the read-only lookup (Airtable::Client#find_by_code_url) found in the Approved Projects table for one ship's code URL, sorted the way the
  # push needs it. Lives in memory for one ship: nothing here is stored or logged (the emails it compares are other programs' data).
  #
  #   own_record_id  the row this very ship already has there (a create that landed after an unclear failure): adopt it, create nothing
  #   others         rows of the same code URL from other programs: named in the duplicate justification, as Save Point does
  #   teammates      Battletown rows of the same code URL for another person (a teammate on the same repo), named without the person
  class Lookup
    Entry = Data.define(:record_id, :program_ids, :program_names, :approved_at, :hours, :email)

    attr_reader :entries

    def initialize(records, ship:, key:, config:)
      @ship = ship
      @config = config
      @entries = Array(records).filter_map { |record| entry(record, key) }
    end

    def own_record_id
      approved = Row.approved_on(@ship)
      hours = Row.hours(@ship)
      entries.find { |entry| ours?(entry) && same_person?(entry) && entry.approved_at == approved && entry.hours && (entry.hours - hours).abs < 0.005 }&.record_id
    end

    def others = entries.reject { |entry| ours?(entry) }

    def teammates = entries.select { |entry| ours?(entry) && entry.email.present? && !same_person?(entry) }

    private

    def ours?(entry) = entry.program_ids.include?(@config.program_record_id)

    def same_person?(entry) = entry.email.present? && @ship.user.email.present? && entry.email.casecmp?(@ship.user.email.to_s.strip)

    # Only rows whose code URL is exactly this one once normalised: FIND matched a substring, so "github.com/a/b" also found "github.com/a/bc".
    def entry(record, key)
      fields = record["fields"].to_h
      return unless CodeUrl.key(fields[@config.field(:code_url)]) == key

      Entry.new(
        record_id: record["id"],
        program_ids: Array(fields[@config.field(:program)]).map(&:to_s),
        program_names: Array(fields[@config.read_field(:program_name)]).flat_map { |name| name.to_s.split(",") }.map(&:strip).compact_blank,
        approved_at: fields[@config.field(:approved_at)].to_s.first(10).presence,
        hours: (Float(fields[@config.field(:hours)], exception: false) if fields[@config.field(:hours)]),
        email: Array(fields[@config.field(:email)]).first.to_s.strip.presence
      )
    end
  end
end
