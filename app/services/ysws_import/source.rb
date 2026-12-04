module YswsImport
  # A source answers three questions: the ships for an email, how many ships the program has (the admin status line), and a screenshot's bytes.
  # Source::Airtable reads the Unified YSWS base; Fake needs nothing.
  module Source
    # Reads config/airtable.yml's approved-projects table through the one Airtable client. Read-only. The program's rows are fetched whole
    # (a few hundred, only the named fields) and kept 5 minutes in this process, then matched by email here, so the lookup does not depend on
    # how Airtable names its email field in a formula.
    class Airtable
      CACHE_FOR = 5.minutes
      # Airtable failed (down, rate limited, slow): every lookup says "unavailable" at once for this long, or for the 429's Retry-After if longer,
      # so an outage costs each sign-in nothing instead of up to 20 pages of timeouts. Shared by every instance in this process.
      BREAKER_FOR = 60.seconds
      # The most one lookup (the whole table fetch, all pages) may take on the sign-in path. Over it counts as a failure.
      DEADLINE = 5.seconds

      # Raised instead of an answer while the breaker is open or a fetch failed. Never "no match": callers must not record a failed lookup as a
      # finished one (the Matcher stamps ysws_import_checked_at only after an answer).
      class Unavailable < StandardError; end

      FILL_LOCK = Mutex.new
      BREAKER = { until: nil }

      def self.breaker_open? = BREAKER[:until].present? && Time.current < BREAKER[:until]
      def self.reset_breaker! = BREAKER[:until] = nil

      def self.trip_breaker!(error)
        wait = [ BREAKER_FOR, error.try(:retry_after).to_i.seconds ].max
        BREAKER[:until] = Time.current + wait
      end

      def initialize(client: nil, program: Program.find("crescent"))
        @client = client
        @program = program
      end

      def ships_for(email, program: @program)
        key = email.to_s.strip.downcase
        return [] if key.blank?

        by_email(program).fetch(key, [])
      end

      # [rows, rows_with_an_email] for the staff status line, always fresh.
      def status(program: @program)
        rows = fetch_rows(program)
        [ rows.size, rows.count { |row| email_of(row).present? } ]
      end

      def screenshot_bytes(ship, timeout: nil) = client.download_attachment(ship.screenshot_url, timeout: timeout)

      private

      def client = @client ||= ::Airtable::Client.new

      # One thread fills a cold cache (the rest wait for the lock, then find it warm or the breaker open). Any failure opens the breaker and raises
      # Unavailable; nothing failed is cached as an answer.
      def by_email(program)
        key = "ysws_import/rows/v1/#{program.key}"
        cached = ProcessCache.store.read(key)
        return cached if cached
        raise Unavailable, "breaker_open" if self.class.breaker_open?

        FILL_LOCK.synchronize do
          ProcessCache.fetch(key, expires_in: CACHE_FOR) do
            raise Unavailable, "breaker_open" if self.class.breaker_open?

            begin
              Timeout.timeout(DEADLINE) { index_rows(program) }
            rescue StandardError => error
              self.class.trip_breaker!(error)
              raise Unavailable, error.class.name
            end
          end
        end
      end

      def index_rows(program)
        # A plain hash (no default proc): the cache copies what it stores, and a hash with a block cannot be copied.
        index = {}
        fetch_rows(program).each do |row|
          email = email_of(row)
          (index[email] ||= []) << ship_of(row, program) if email.present?
        end
        index
      end

      def fetch_rows(program) = client.list_program_rows(program: program.ysws_name)

      def field(row, *names)
        wanted = names.map { |name| normal(name) }
        row.fetch("fields", {}).each { |key, value| return value if wanted.include?(normal(key)) && value.present? }
        nil
      end

      def normal(name) = name.to_s.downcase.gsub(/[^a-z0-9]/, "")

      def email_of(row)
        value = field(row, "Email (Trimmed, Lowercased)") || field(row, "Email")
        value.to_s.strip.downcase.presence
      end

      def ship_of(row, program)
        code_url = field(row, "Code URL").to_s.strip
        attachment = Array(field(row, "Screenshot")).first
        thumb = attachment.is_a?(Hash) ? (attachment.dig("thumbnails", "large", "url") || attachment["url"]) : nil
        Ship.new(record_id: row.fetch("id"), title: Text.title_from(code_url, program.fallback_title), description: Text.plain(field(row, "Description")),
                 code_url: Text.https_url(code_url), playable_url: Text.https_url(field(row, "Playable URL")), screenshot_url: thumb,
                 approved_on: Text.date(field(row, "Approved At")), hours: Text.hours(field(row, "Override Hours Spent"), field(row, "Hours Spent")))
      end
    end
  end
end
