module Airtable
  # Where approved ships go: Battletown's own submission base, a "YSWS Project Submission" table with Save Point's field set (the `unified_submissions:`
  # part of config/airtable.yml; docs/unified-airtable-setup.md). `Airtable::SubmissionConfig.current`; `current.with(...)` builds a variant for a test.
  #
  # The base is made by the owner, so the ids may be BLANK: a blank id is allowed here and makes the config `configured?` false, and the push then
  # does nothing at all. A filled-in id that does not look like one fails at load, like the NPS config.
  class SubmissionConfig < Data.define(:base_id, :table_id, :fields, :allow_incomplete, :tick_submit, :screenshot_url_ttl, :awaiting_signin_retry_hours,
                                 :awaiting_signin_max_days, :batch_size, :min_interval, :run_cap, :open_timeout, :read_timeout, :settle_seconds,
                                 :max_attempts, :quarantine_after, :backoff_cap_minutes, :default_retry_after, :halt_cooldown_minutes, :base_url)
    # The fields a row can carry, by logical name, in Save Point's order (hackclub/savepoint AirtableFields.ship), plus our key.
    LOGICAL_FIELDS = %i[ship_id code_url playable_url first_name last_name email screenshot description github_username address_line_1 address_line_2
                        city state country zip birthday hours justification_hackatime justification_hackatime_id justification_deflation
                        justification_additional duplicate_justification submit_to_unified justification_technical justification_alternate].freeze
    # Fields that may stay unmapped without stopping the push (the technical features box is new, and older configs do not list an id for it; the
    # Ship ID column is not wanted: without it the key rides in Additional Justification, Row.marker).
    OPTIONAL_FIELDS = %i[ship_id justification_technical justification_alternate].freeze
    # The exact field NAMES of the table (docs/unified-airtable-setup.md and the admin page read them; the push only ever uses ids).
    FIELD_NAMES = {
      ship_id: "Battletown Ship ID", code_url: "Code URL", playable_url: "Playable URL", first_name: "First Name", last_name: "Last Name",
      email: "Email", screenshot: "Screenshot", description: "Description", github_username: "GitHub Username", address_line_1: "Address (Line 1)",
      address_line_2: "Address (Line 2)", city: "City", state: "State / Province", country: "Country", zip: "ZIP / Postal Code", birthday: "Birthday",
      hours: "Optional - Override Hours Spent", justification_hackatime: "Justification - Hackatime Project Name(s) + Date Range(s)",
      justification_hackatime_id: "Justification - Submitter Hackatime ID", justification_deflation: "Justification - Deflation Justification",
      justification_additional: "Justification - Additional Justification", duplicate_justification: "Optional - Override Duplicate Justification",
      submit_to_unified: "Automation - Submit to Unified YSWS", justification_technical: "Justification - Specific Technical Features",
      justification_alternate: "Justification - Alternate Tracking Method"
    }.freeze
    BASE_ID = /\Aapp[A-Za-z0-9]{14}\z/
    TABLE_ID = /\Atbl[A-Za-z0-9]{14}\z/
    FIELD_ID = /\Afld[A-Za-z0-9]{14}\z/

    def self.current
      @current ||= from_hash(Rails.application.config_for(:airtable).fetch(:unified_submissions))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      new(
        base_id: optional_id(raw, :base_id, BASE_ID),
        table_id: optional_id(raw, :table_id, TABLE_ID),
        fields: field_ids(raw.fetch(:fields)),
        allow_incomplete: raw.fetch(:allow_incomplete) == true,
        tick_submit: raw.fetch(:tick_submit) == true,
        screenshot_url_ttl: whole(raw, :screenshot_url_ttl_seconds, max: 7 * 24 * 3600),
        awaiting_signin_retry_hours: whole(raw, :awaiting_signin_retry_hours),
        awaiting_signin_max_days: whole(raw, :awaiting_signin_max_days),
        batch_size: whole(raw, :batch_size, max: 1), # one ship per request
        min_interval: interval(raw.fetch(:min_interval_seconds)),
        run_cap: whole(raw, :run_cap),
        open_timeout: whole(raw, :open_timeout_seconds),
        read_timeout: whole(raw, :read_timeout_seconds),
        settle_seconds: whole(raw, :settle_seconds),
        max_attempts: whole(raw, :max_attempts, max: 9), # the table allows 10 attempts; one is left for the final failure
        quarantine_after: whole(raw, :quarantine_after, max: 100),
        backoff_cap_minutes: whole(raw, :backoff_cap_minutes),
        default_retry_after: whole(raw, :default_retry_after_seconds),
        halt_cooldown_minutes: whole(raw, :halt_cooldown_minutes),
        base_url: Config::DEFAULT_BASE_URL
      )
    end

    def self.optional_id(raw, key, format)
      value = raw.fetch(key).to_s.strip
      return "" if value.empty?
      raise ArgumentError, "airtable.yml: unified_submissions.#{key} does not look right" unless value.match?(format)

      value
    end
    private_class_method :optional_id

    def self.whole(raw, key, max: nil)
      value = Integer(raw.fetch(key))
      raise ArgumentError, "airtable.yml: unified_submissions.#{key} must be a positive whole number#{" up to #{max}" if max}" unless value.positive? && (max.nil? || value <= max)

      value
    end
    private_class_method :whole

    def self.interval(value)
      number = Float(value)
      raise ArgumentError, "airtable.yml: unified_submissions.min_interval_seconds must be at least #{Config::MIN_INTERVAL}" if number < Config::MIN_INTERVAL

      number
    end
    private_class_method :interval

    # Every logical name must be listed (so a missing one is a visible blank, not a silent gap); a blank id leaves it unmapped.
    def self.field_ids(raw)
      names = raw.keys.map(&:to_sym)
      unknown = names - LOGICAL_FIELDS
      missing = LOGICAL_FIELDS - OPTIONAL_FIELDS - names
      raise ArgumentError, "airtable.yml: unknown unified_submissions.fields #{unknown.join(', ')}" if unknown.any?
      raise ArgumentError, "airtable.yml: unified_submissions.fields is missing #{missing.join(', ')}" if missing.any?

      raw.each_with_object({}) do |(name, id), mapped|
        next if id.to_s.strip.empty?
        raise ArgumentError, "airtable.yml: unified_submissions.fields.#{name} must be a field id (fld...)" unless id.to_s.match?(FIELD_ID)

        mapped[name.to_sym] = id.to_s
      end.freeze
    end
    private_class_method :field_ids

    def field(logical) = fields[logical.to_sym]

    # The ids still to be pasted in, by logical name ("base_id", "table_id", then the fields). Empty when the base is set up.
    def blanks
      [ ("base_id" if base_id.blank?), ("table_id" if table_id.blank?), *(LOGICAL_FIELDS - OPTIONAL_FIELDS - fields.keys).map(&:to_s) ].compact
    end

    def configured? = blanks.empty?

    # No marker field: an unclear create is looked up by "Battletown Ship ID" when that column is mapped (Airtable::Client#find_by_field_value),
    # else by the reference sentence in Additional Justification (Airtable::Client#find_by_text).
    def marker? = false

    def read_only? = false

    def records_path = Config.records_path_for(base_id, table_id)
  end
end
