module Orders
  # The staff CSV of orders (Admin::OrdersController#export). One row per order, newest-queue order, at most `export_max_rows` rows.
  # Columns: order id, created_at (UTC), status, item name, coins, kind, tracking carrier, age in days. The person's display name and
  # Slack id (and the ship-to COUNTRY, the one plain-text part of a shipping address) are added only when `include_contact` is true,
  # and never an email, a street, a city, a phone, any other part of an address, or a tracking number. Every cell is quoted,
  # line breaks inside a cell become spaces, and a cell that starts with = + - @ (or a tab or carriage return, even after spaces) gets a
  # leading apostrophe so a spreadsheet cannot run it as a formula. The rows are read in slices of ids, so a large export never holds
  # them all in memory; `each_line` is an Enumerator the controller streams.
  class CsvExport
    BASE_COLUMNS = %w[order_id created_at status item_name coins kind tracking_carrier age_days].freeze
    CONTACT_COLUMNS = %w[display_name slack_id ship_country].freeze
    # What the order is expected to cost Hack Club (Orders::CostSnapshot, staff only): US dollars, its region, whether the blended cost was used,
    # and what Hack Club actually paid (Orders::RecordPaid), empty until staff enter it.
    COST_COLUMNS = %w[cost_usd cost_region cost_estimated paid_usd].freeze
    OPTION_COLUMNS = %w[options].freeze
    SLICE = 500
    FORMULA_START = /\A[[:space:]]*[=+\-@\t\r]/

    # A cell as it goes into the file: text, quoted, safe from formula injection.
    def self.cell(value)
      text = value.to_s.gsub(/[\r\n]+/, " ")
      text = "'#{text}" if text.match?(FORMULA_START)
      %("#{text.gsub('"', '""')}")
    end

    attr_reader :include_contact

    def initialize(scope:, include_contact: false, max: Config.current.export_max_rows, now: Time.current)
      @scope = scope
      @include_contact = include_contact
      @max = max
      @now = now
    end

    def columns = (include_contact ? BASE_COLUMNS + CONTACT_COLUMNS : BASE_COLUMNS) + COST_COLUMNS + OPTION_COLUMNS

    # The ids to export, in queue order, cut at the cap. Computed once.
    def ids
      @ids ||= @scope.limit(@max + 1).pluck(:id)
    end

    def truncated? = ids.size > @max

    def row_count = [ ids.size, @max ].min

    # What goes into the audit row: the filter and how many rows left the building (no names, no ids of people).
    def audit_metadata(filters)
      { filter_status: filters[:status], filter_kind: filters[:kind], filter_query: audit_query(filters[:q]), include_contact: include_contact,
        row_count: row_count, truncated: truncated? }
    end

    def each_line
      Enumerator.new do |lines|
        lines << line(columns)
        ids.first(@max).each_slice(SLICE) do |slice|
          orders = Order.includes(:user, :address, :current_option_selections).where(id: slice).index_by(&:id)
          slice.each { |id| lines << line(values(orders.fetch(id))) if orders.key?(id) }
        end
      end
    end

    private

    def line(cells) = "#{cells.map { |cell| self.class.cell(cell) }.join(',')}\r\n"

    def values(order)
      row = [ order.id, order.created_at.utc.iso8601, order.status, order.prize_name, order.coins, order.kind, order.tracking_carrier,
              order.age_days(@now) ]
      row += [ order.user.display_name, order.user.slack_id, order.address&.country ] if include_contact
      row += [ order.cost_cents && format("%.2f", order.cost_cents / 100.0), order.cost_region, (order.cost_estimated if order.cost_cents),
              order.paid_cents && format("%.2f", order.paid_cents / 100.0) ]
      row + [ order.options_labeled ]
    end

    # A search term goes in the audit row only when it looks like an item name or order number (never an email or a long string).
    def audit_query(term)
      term if term.to_s.match?(/\A[\p{L}\p{N} #._'-]{1,60}\z/)
    end
  end
end
