module Airtable
  # The NPS push's settings from config/airtable.yml (`Airtable::Config.current`; `current.with(...)` builds a variant for a test).
  # Validated on load, so a typo in an id fails at boot of the first push instead of as a 422 from Airtable.
  class Config < Data.define(:base_id, :table_id, :program_record_id, :program_name, :fields, :marker_field_name, :tag, :marker_prefix, :batch_size,
                       :min_interval, :run_cap, :open_timeout, :read_timeout, :settle_seconds, :max_attempts, :backoff_cap_minutes,
                       :default_retry_after, :halt_cooldown_minutes, :base_url)
    DEFAULT_BASE_URL = "https://api.airtable.com".freeze
    LOGICAL_FIELDS = %i[score program email doing_well improve answered_at marker].freeze
    # What the survey is for: a row missing one of these is reported as a gap (answered_at and marker are plumbing, not content).
    CONTENT_FIELDS = %i[score program email doing_well improve].freeze
    MAX_BATCH = 10 # Airtable's limit for one create request
    MIN_INTERVAL = 0.2 # 5 requests a second per base is Airtable's limit

    def self.current
      @current ||= from_hash(Rails.application.config_for(:airtable).fetch(:nps))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      new(
        base_id: pattern(raw, :base_id, /\Aapp[A-Za-z0-9]{14}\z/),
        table_id: pattern(raw, :table_id, /\Atbl[A-Za-z0-9]{14}\z/),
        program_record_id: pattern(raw, :program_record_id, /\Arec[A-Za-z0-9]{14}\z/),
        program_name: pattern(raw, :program_name, /\A[A-Za-z0-9 ]{1,40}\z/),
        fields: field_ids(raw.fetch(:fields)),
        marker_field_name: marker_name(raw.fetch(:marker_field_name)),
        tag: pattern(raw, :tag, /\A[a-z0-9-]{1,30}\z/),
        marker_prefix: pattern(raw, :marker_prefix, /\A[a-z0-9-]{1,12}\z/),
        batch_size: whole(raw, :batch_size, max: MAX_BATCH),
        min_interval: interval(raw.fetch(:min_interval_seconds)),
        run_cap: whole(raw, :run_cap),
        open_timeout: whole(raw, :open_timeout_seconds),
        read_timeout: whole(raw, :read_timeout_seconds),
        settle_seconds: whole(raw, :settle_seconds),
        max_attempts: whole(raw, :max_attempts, max: 9), # the table allows 10 attempts; one is left for the final failure
        backoff_cap_minutes: whole(raw, :backoff_cap_minutes),
        default_retry_after: whole(raw, :default_retry_after_seconds),
        halt_cooldown_minutes: whole(raw, :halt_cooldown_minutes),
        base_url: DEFAULT_BASE_URL
      )
    end

    def self.pattern(raw, key, format)
      value = raw.fetch(key).to_s
      raise ArgumentError, "airtable.yml: nps.#{key} does not look right" unless value.match?(format)

      value
    end
    private_class_method :pattern

    def self.whole(raw, key, max: nil)
      value = Integer(raw.fetch(key))
      raise ArgumentError, "airtable.yml: nps.#{key} must be a positive whole number#{" up to #{max}" if max}" unless value.positive? && (max.nil? || value <= max)

      value
    end
    private_class_method :whole

    def self.interval(value)
      number = Float(value)
      raise ArgumentError, "airtable.yml: nps.min_interval_seconds must be at least #{MIN_INTERVAL} (Airtable allows 5 requests a second per base)" if number < MIN_INTERVAL

      number
    end
    private_class_method :interval

    # Only known logical names, only field ids; a blank id leaves that name unmapped.
    def self.field_ids(raw)
      unknown = raw.keys.map(&:to_sym) - LOGICAL_FIELDS
      raise ArgumentError, "airtable.yml: unknown field names #{unknown.join(', ')}" if unknown.any?

      raw.each_with_object({}) do |(name, id), mapped|
        next if id.blank?
        raise ArgumentError, "airtable.yml: nps.fields.#{name} must be a field id (fld...)" unless id.to_s.match?(/\Afld[A-Za-z0-9]{14}\z/)

        mapped[name.to_sym] = id.to_s
      end.freeze
    end
    private_class_method :field_ids

    # The name goes inside a formula's braces, so no character that could end it or the string around it.
    def self.marker_name(value)
      name = value.to_s
      raise ArgumentError, "airtable.yml: nps.marker_field_name must be a plain field name" unless name.match?(/\A[^{}"\\\p{Cntrl}]{1,100}\z/)

      name
    end
    private_class_method :marker_name

    def field(logical) = fields[logical.to_sym]

    # The logical names left out of every row because no existing field is mapped to them. Never fixed by adding a field in Airtable.
    def gaps = CONTENT_FIELDS - fields.keys

    # A marker can be written and looked up only when both its field id and its name are known.
    def marker? = fields.key?(:marker) && marker_field_name.present?

    def records_path = self.class.records_path_for(base_id, table_id)

    # The one place the API's records path is spelled: any table (the Unified push's submission and lookup configs, and the read-only
    # approved-projects import, YswsImport, use the same host and pacing).
    def self.records_path_for(base_id, table_id)
      raise ArgumentError, "not an Airtable base and table id" unless base_id.to_s.match?(/\Aapp[A-Za-z0-9]{14}\z/) && table_id.to_s.match?(/\Atbl[A-Za-z0-9]{14}\z/)

      "/v0/#{base_id}/#{table_id}"
    end

    # The Unified YSWS base's approved-projects table (config/airtable.yml approved_projects): where people's ships in other programs are read.
    Projects = Data.define(:base_id, :table_id, :program_field, :email_fields, :fields)

    def self.projects
      raw = Rails.application.config_for(:airtable).fetch(:approved_projects)
      Projects.new(base_id: raw.fetch(:base_id), table_id: raw.fetch(:table_id), program_field: raw.fetch(:program_field),
                   email_fields: raw.fetch(:email_fields).freeze, fields: raw.fetch(:fields).freeze)
    end
  end
end
