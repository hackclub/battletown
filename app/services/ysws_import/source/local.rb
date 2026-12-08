module YswsImport
  module Source
    # The lookup every web request uses: the program's ships from the local table (YswsShip), by email, one indexed query, no network. Kept
    # fresh by YswsImport::Sync. Same three questions as the Airtable source.
    class Local
      def initialize(program: Program.find("crescent"))
        @program = program
      end

      def ships_for(email, program: @program)
        key = YswsShip.normalize(email)
        return [] if key.blank?

        YswsShip.listed.where(ysws: program.key, email: key).map { |row| ship_of(row) }
      end

      # [ships, ships_with_an_email] for the staff status line.
      def status(program: @program)
        scope = YswsShip.where(ysws: program.key)
        [ scope.count, scope.where.not(email: "").count ]
      end

      # The synced picture (WebP), read from the table: a "local:<record id>" link means one is held. A record id is unique across the
      # whole base, so it names the ship whichever program it belongs to.
      def screenshot_bytes(ship, timeout: nil)
        YswsShip.where(record_id: ship.record_id).pick(:screenshot)
      end

      private

      def ship_of(row)
        Ship.new(record_id: row.record_id, title: row.title, description: row.description, code_url: row.code_url, playable_url: row.playable_url,
                 screenshot_url: (row[:has_screenshot] ? "local:#{row.record_id}" : nil), approved_on: row.approved_on, hours: row.hours)
      end
    end
  end
end
