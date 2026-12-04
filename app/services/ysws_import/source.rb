module YswsImport
  # A source answers three questions: the ships for an email, how many ships the program has (the admin status line), and a screenshot's bytes.
  # Source::Airtable reads the Unified YSWS base; Fake needs nothing.
  module Source
    # Reads config/airtable.yml's approved-projects table through the one Airtable client. Read-only. The program's rows are fetched whole
    # (a few hundred, only the named fields) and indexed by email here, so nothing depends on how Airtable names its email field in a formula.
    # Only YswsImport::Sync uses it: web requests read the local copy (Source::Local).
    class Airtable
      # Airtable failed (down, rate limited, slow): every lookup says "unavailable" at once for this long, or for the 429's Retry-After if longer,
      # so an outage costs nothing but one failed sync per minute at most (the sync runs hourly). Shared by every instance in this process.
      BREAKER_FOR = 60.seconds
      # The most one table fetch (all pages) may take. Over it counts as a failure.
      DEADLINE = 60.seconds

      # Raised instead of rows while the breaker is open, another fetch is running, or a fetch failed.
      # Its message is a safe reason for the admin page and the log: the Airtable error's code and HTTP status ("not_found (404)"), else the inner
      # class name. Never a token, a URL or a field value (Airtable::Error's own message is only its code and status).
      class Unavailable < StandardError
        def self.reason_for(error)
          reason = error.is_a?(::Airtable::Error) ? [ error.code, ("(#{error.status})" if error.status) ].compact.join(" ") : error.class.name.to_s
          reason.gsub(/[^A-Za-z0-9_:() ]/, "").first(80).presence || "unknown"
        end

        def safe_reason = message
      end
      class Busy < Unavailable; end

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

      # Every approved ship of the program with an email, as [[email, Ship], ...]: the whole table, fetched whole (a few hundred rows). Used only by
      # YswsImport::Sync, in the background. Failures open the breaker (see below) and raise Unavailable; nothing failed is returned as an answer.
      def all_ships(program: @program, deadline: DEADLINE)
        raise Unavailable, "breaker_open" if self.class.breaker_open?
        raise Busy, "busy" unless FILL_LOCK.try_lock # single flight: one fetch at a time, the rest do not queue

        begin
          Timeout.timeout(deadline) { rows_with_email(program) }
        rescue StandardError => error
          self.class.trip_breaker!(error)
          raise Unavailable, Unavailable.reason_for(error)
        ensure
          FILL_LOCK.unlock
        end
      end

      # [rows, rows_with_an_email] for the staff status line, always fresh.
      def status(program: @program)
        rows = fetch_rows(program)
        [ rows.size, rows.count { |row| email_of(row).present? } ]
      end

      def screenshot_bytes(ship, timeout: nil) = client.download_attachment(ship.screenshot_url, timeout: timeout)

      private

      def client = @client ||= ::Airtable::Client.new

      def rows_with_email(program)
        fetch_rows(program).filter_map do |row|
          email = email_of(row)
          [ email, ship_of(row, program) ] if email.present?
        end
      end

      def fetch_rows(program) = client.list_program_rows(program: program.ysws_name)

      def field(row, *names)
        wanted = names.map { |name| normal(name) }
        row.fetch("fields", {}).each { |key, value| return value if wanted.include?(normal(key)) && value.present? }
        nil
      end

      def normal(name) = name.to_s.downcase.gsub(/[^a-z0-9]/, "")

      def email_of(row)
        value = field(row, "Email - Trimmed & Lowercased") || field(row, "Email")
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
