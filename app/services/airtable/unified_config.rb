module Airtable
  # The settings of the push of approved ships to the Unified YSWS Projects DB, from the `unified:` part of config/airtable.yml
  # (`Airtable::UnifiedConfig.current`; `current.with(...)` builds a variant for a test). Validated on load like Airtable::Config, so a typo in an
  # id fails at the first push instead of as a 422 from the shared base.
  #
  # Airtable::Client takes either config: it reads base_url, batch_size, min_interval, the timeouts and records_path, and the lookup methods ask
  # for what they need (`marker?` is false here: these rows carry no marker, a lookup goes by the code URL instead).
  class UnifiedConfig < Data.define(:base_id, :table_id, :program_record_id, :fields, :read_fields, :code_url_field_name, :batch_size,
                              :min_interval, :lookup_max_records, :run_cap, :open_timeout, :read_timeout, :settle_seconds, :max_attempts,
                              :backoff_cap_minutes, :default_retry_after, :halt_cooldown_minutes, :base_url)
    # What a row may carry, by logical name. Only existing fields of the Approved Projects table are ever mapped to these.
    LOGICAL_FIELDS = %i[code_url playable_url description email github_username program approved_at hours hours_justification
                        duplicate_justification].freeze
    # Read back by the lookup, never written.
    READ_FIELDS = %i[program_name].freeze
    # A row without one of these is missing something Save Point's rows always have: reported as a gap on the admin page.
    CONTENT_FIELDS = %i[code_url playable_url description email github_username program approved_at hours hours_justification].freeze
    # Fields of the Approved Projects table that Save Point's rows carry and Battletown cannot fill, because it does not hold the data (or, for the
    # screenshot, because ship pictures are private to the player and staff and are never given a public link). Never invented, never sent: the
    # admin page lists them so the owner can decide (the PR that added this push explains each one).
    NOT_HELD = [ "First Name", "Last Name", "Birthday", "Address (Line 1)", "Address (Line 2)", "City", "State / Province", "ZIP / Postal Code",
                 "Country", "Screenshot" ].freeze

    def self.current
      @current ||= from_hash(Rails.application.config_for(:airtable).fetch(:unified))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      new(
        base_id: pattern(raw, :base_id, /\Aapp[A-Za-z0-9]{14}\z/),
        table_id: pattern(raw, :table_id, /\Atbl[A-Za-z0-9]{14}\z/),
        program_record_id: pattern(raw, :program_record_id, /\Arec[A-Za-z0-9]{14}\z/),
        fields: field_ids(raw.fetch(:fields), LOGICAL_FIELDS, "fields"),
        read_fields: field_ids(raw.fetch(:read_fields), READ_FIELDS, "read_fields"),
        code_url_field_name: field_name(raw.fetch(:code_url_field_name)),
        batch_size: whole(raw, :batch_size, max: 1), # one ship per request: each has its own lookup first
        min_interval: interval(raw.fetch(:min_interval_seconds)),
        lookup_max_records: whole(raw, :lookup_max_records, max: 100),
        run_cap: whole(raw, :run_cap),
        open_timeout: whole(raw, :open_timeout_seconds),
        read_timeout: whole(raw, :read_timeout_seconds),
        settle_seconds: whole(raw, :settle_seconds),
        max_attempts: whole(raw, :max_attempts, max: 9), # the table allows 10 attempts; one is left for the final failure
        backoff_cap_minutes: whole(raw, :backoff_cap_minutes),
        default_retry_after: whole(raw, :default_retry_after_seconds),
        halt_cooldown_minutes: whole(raw, :halt_cooldown_minutes),
        base_url: Config::DEFAULT_BASE_URL
      )
    end

    def self.pattern(raw, key, format)
      value = raw.fetch(key).to_s
      raise ArgumentError, "airtable.yml: unified.#{key} does not look right" unless value.match?(format)

      value
    end
    private_class_method :pattern

    def self.whole(raw, key, max: nil)
      value = Integer(raw.fetch(key))
      raise ArgumentError, "airtable.yml: unified.#{key} must be a positive whole number#{" up to #{max}" if max}" unless value.positive? && (max.nil? || value <= max)

      value
    end
    private_class_method :whole

    def self.interval(value)
      number = Float(value)
      raise ArgumentError, "airtable.yml: unified.min_interval_seconds must be at least #{Config::MIN_INTERVAL} (Airtable allows 5 requests a second per base)" if number < Config::MIN_INTERVAL

      number
    end
    private_class_method :interval

    # Only known logical names, only field ids; a blank id leaves that name unmapped.
    def self.field_ids(raw, known, section)
      unknown = raw.keys.map(&:to_sym) - known
      raise ArgumentError, "airtable.yml: unknown unified.#{section} names #{unknown.join(', ')}" if unknown.any?

      raw.each_with_object({}) do |(name, id), mapped|
        next if id.blank?
        raise ArgumentError, "airtable.yml: unified.#{section}.#{name} must be a field id (fld...)" unless id.to_s.match?(/\Afld[A-Za-z0-9]{14}\z/)

        mapped[name.to_sym] = id.to_s
      end.freeze
    end
    private_class_method :field_ids

    # The name goes inside a formula's braces, so no character that could end it or the string around it.
    def self.field_name(value)
      name = value.to_s
      raise ArgumentError, "airtable.yml: unified.code_url_field_name must be a plain field name" unless name.match?(/\A[^{}"\\\p{Cntrl}]{1,100}\z/)

      name
    end
    private_class_method :field_name

    def field(logical) = fields[logical.to_sym]

    def read_field(logical) = read_fields[logical.to_sym]

    # Logical names left out of every row because no existing field is mapped to them. Never fixed by adding a field in Airtable.
    def gaps = CONTENT_FIELDS - fields.keys

    # These rows carry no marker (the table has no field for one): Airtable::Client#find_by_marker refuses this config.
    def marker? = false

    def records_path = Config.records_path_for(base_id, table_id)
  end
end
