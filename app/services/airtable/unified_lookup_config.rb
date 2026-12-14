module Airtable
  # The READ-ONLY lookup in the Unified YSWS Projects DB's "Approved Projects" table, as Save Point makes it (Ship::EarlierShip in
  # hackclub/savepoint) and one step further: the rows that carry a ship's code URL, its playable link or the player's email are read (Airtable::Client
  # #search_unified), before approval (a possible double claim, Ships::ApprovalBlockers) and before an approved ship is sent, so the submission row can
  # say why the code URL is there already ("Optional - Override Duplicate Justification"). From the `unified_lookup:` part of config/airtable.yml.
  #
  # `read_only?` is true: Airtable::Client refuses to create anything with this config. Battletown writes nothing to this table.
  class UnifiedLookupConfig < Data.define(:base_id, :table_id, :program_record_id, :fields, :code_url_field_name, :playable_url_field_name, :email_field_name, :lookup_max_records, :min_interval,
                                    :open_timeout, :read_timeout, :review_open_timeout, :review_read_timeout, :base_url)
    LOGICAL_FIELDS = %i[code_url program approved_at hours email program_name playable_url hours_justification description created].freeze

    def self.current
      @current ||= from_hash(Rails.application.config_for(:airtable).fetch(:unified_lookup))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      new(
        base_id: pattern(raw, :base_id, /\Aapp[A-Za-z0-9]{14}\z/),
        table_id: pattern(raw, :table_id, /\Atbl[A-Za-z0-9]{14}\z/),
        program_record_id: pattern(raw, :program_record_id, /\Arec[A-Za-z0-9]{14}\z/),
        fields: field_ids(raw.fetch(:fields)),
        code_url_field_name: field_name(raw.fetch(:code_url_field_name), :code_url_field_name),
        playable_url_field_name: field_name(raw.fetch(:playable_url_field_name), :playable_url_field_name),
        email_field_name: field_name(raw.fetch(:email_field_name), :email_field_name),
        lookup_max_records: whole(raw, :lookup_max_records, max: 100),
        min_interval: interval(raw.fetch(:min_interval_seconds)),
        open_timeout: whole(raw, :open_timeout_seconds),
        read_timeout: whole(raw, :read_timeout_seconds),
        review_open_timeout: whole(raw, :review_open_timeout_seconds),
        review_read_timeout: whole(raw, :review_read_timeout_seconds),
        base_url: Config::DEFAULT_BASE_URL
      )
    end

    def self.pattern(raw, key, format)
      value = raw.fetch(key).to_s
      raise ArgumentError, "airtable.yml: unified_lookup.#{key} does not look right" unless value.match?(format)

      value
    end
    private_class_method :pattern

    def self.whole(raw, key, max: nil)
      value = Integer(raw.fetch(key))
      raise ArgumentError, "airtable.yml: unified_lookup.#{key} must be a positive whole number#{" up to #{max}" if max}" unless value.positive? && (max.nil? || value <= max)

      value
    end
    private_class_method :whole

    def self.interval(value)
      number = Float(value)
      raise ArgumentError, "airtable.yml: unified_lookup.min_interval_seconds must be at least #{Config::MIN_INTERVAL}" if number < Config::MIN_INTERVAL

      number
    end
    private_class_method :interval

    def self.field_ids(raw)
      unknown = raw.keys.map(&:to_sym) - LOGICAL_FIELDS
      raise ArgumentError, "airtable.yml: unknown unified_lookup.fields #{unknown.join(', ')}" if unknown.any?

      raw.each_with_object({}) do |(name, id), mapped|
        raise ArgumentError, "airtable.yml: unified_lookup.fields.#{name} must be a field id (fld...)" unless id.to_s.match?(/\Afld[A-Za-z0-9]{14}\z/)

        mapped[name.to_sym] = id.to_s
      end.freeze
    end
    private_class_method :field_ids

    # The name goes inside a formula's braces, so no character that could end it or the string around it.
    def self.field_name(value, key)
      name = value.to_s
      raise ArgumentError, "airtable.yml: unified_lookup.#{key} must be a plain field name" unless name.match?(/\A[^{}"\\\p{Cntrl}]{1,100}\z/)

      name
    end
    private_class_method :field_name

    def field(logical) = fields[logical.to_sym]

    # Reads only (a GET, or the POST to listRecords that searches): the client creates nothing with this config.
    def read_only? = true

    def marker? = false

    def batch_size = 1

    def records_path = Config.records_path_for(base_id, table_id)
  end
end
