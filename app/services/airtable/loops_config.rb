module Airtable
  # Where the Loops user sync writes: the "Users" table of Battletown's own base (the `loops_users:` part of config/airtable.yml; docs/loops-sync.md).
  # `Airtable::LoopsConfig.current`; `current.with(...)` builds a variant for a test.
  #
  # The columns are made by the owner, so a field id may be BLANK: that is allowed here and makes the config `configured?` false, and the sync then
  # does nothing at all. A filled-in id that does not look like one fails at load, like the other configs.
  class LoopsConfig < Data.define(:base_id, :table_id, :fields, :batch_size, :min_interval, :run_cap, :refresh_hours, :open_timeout,
                                  :read_timeout, :base_url)
    # What a row can carry, by logical name. Nothing else is ever sent. `email` is the key rows are matched on.
    LOGICAL_FIELDS = %i[email first_name last_name current_project last_shipped_at last_signed_in_at unshipped_project unshipped_hours started_coding_at].freeze
    # The exact column NAMES (docs/loops-sync.md and the admin banner read them; the sync only ever uses ids). `Email`, `first_name` and `last_name` are plain data
    # columns (a formula column, `Loops - Special - setFullName`, joins the two names for email-tools, and is never written). The `Loops - ` ones are what
    # hackclub/email-tools picks up; the part after it is the Loops value or event name (camelCase, prefixed with the program: "battletown").
    FIELD_NAMES = {
      email: "Email", first_name: "first_name", last_name: "last_name", current_project: "Loops - Override - battletownCurrentProject",
      last_shipped_at: "Loops - battletownLastShippedAt", last_signed_in_at: "Loops - battletownLastSignedInAt",
      unshipped_project: "Loops - Override - battletownUnshippedProject", unshipped_hours: "Loops - Override - battletownUnshippedHours",
      started_coding_at: "Loops - battletownStartedCodingAt"
    }.freeze
    BASE_ID = /\Aapp[A-Za-z0-9]{14}\z/
    TABLE_ID = /\Atbl[A-Za-z0-9]{14}\z/
    FIELD_ID = /\Afld[A-Za-z0-9]{14}\z/

    def self.current
      @current ||= from_hash(Rails.application.config_for(:airtable).fetch(:loops_users))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      new(
        base_id: id(raw, :base_id, BASE_ID),
        table_id: id(raw, :table_id, TABLE_ID),
        fields: field_ids(raw.fetch(:fields)),
        batch_size: whole(raw, :batch_size, max: 10), # Airtable's limit per request
        min_interval: interval(raw.fetch(:min_interval_seconds)),
        run_cap: whole(raw, :run_cap, max: 2000),
        refresh_hours: whole(raw, :refresh_hours),
        open_timeout: whole(raw, :open_timeout_seconds),
        read_timeout: whole(raw, :read_timeout_seconds),
        base_url: Config::DEFAULT_BASE_URL
      )
    end

    def self.id(raw, key, format)
      value = raw.fetch(key).to_s.strip
      return "" if value.empty?
      raise ArgumentError, "airtable.yml: loops_users.#{key} does not look right" unless value.match?(format)

      value
    end
    private_class_method :id

    def self.whole(raw, key, max: nil)
      value = Integer(raw.fetch(key))
      raise ArgumentError, "airtable.yml: loops_users.#{key} must be a positive whole number#{" up to #{max}" if max}" unless value.positive? && (max.nil? || value <= max)

      value
    end
    private_class_method :whole

    def self.interval(value)
      number = Float(value)
      raise ArgumentError, "airtable.yml: loops_users.min_interval_seconds must be at least #{Config::MIN_INTERVAL}" if number < Config::MIN_INTERVAL

      number
    end
    private_class_method :interval

    # Every logical name must be listed (a missing one is a visible blank, not a silent gap); a blank id leaves it unmapped.
    def self.field_ids(raw)
      names = raw.keys.map(&:to_sym)
      unknown = names - LOGICAL_FIELDS
      missing = LOGICAL_FIELDS - names
      raise ArgumentError, "airtable.yml: unknown loops_users.fields #{unknown.join(', ')}" if unknown.any?
      raise ArgumentError, "airtable.yml: loops_users.fields is missing #{missing.join(', ')}" if missing.any?

      raw.each_with_object({}) do |(name, id), mapped|
        next if id.to_s.strip.empty?
        raise ArgumentError, "airtable.yml: loops_users.fields.#{name} must be a field id (fld...)" unless id.to_s.match?(FIELD_ID)

        mapped[name.to_sym] = id.to_s
      end.freeze
    end
    private_class_method :field_ids

    def field(logical) = fields[logical.to_sym]

    # The ids still to be pasted in, by logical name ("base_id", "table_id", then the fields). Empty when the table is set up.
    def blanks = [ ("base_id" if base_id.blank?), ("table_id" if table_id.blank?), *(LOGICAL_FIELDS - fields.keys).map(&:to_s) ].compact

    def configured? = blanks.empty?

    def read_only? = false

    def marker? = false

    def records_path = Config.records_path_for(base_id, table_id)
  end
end
