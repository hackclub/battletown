module YswsImport
  # A source answers three questions: the ships for an email, how many ships the program has (the admin status line), and a screenshot's bytes.
  # Source::Airtable reads the Unified YSWS base; Fake needs nothing.
  module Source
    # Reads config/airtable.yml's approved-projects table through the one Airtable client. Read-only. The program's rows are fetched whole
    # (a few hundred, only the named fields) and kept 5 minutes in this process, then matched by email here, so the lookup does not depend on
    # how Airtable names its email field in a formula.
    class Airtable
      CACHE_FOR = 5.minutes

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

      def by_email(program)
        ProcessCache.fetch("ysws_import/rows/v1/#{program.key}", expires_in: CACHE_FOR) do
          index = Hash.new { |hash, key| hash[key] = [] }
          fetch_rows(program).each do |row|
            email = email_of(row)
            index[email] << ship_of(row, program) if email.present?
          end
          index.to_h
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
