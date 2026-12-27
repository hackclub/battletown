# The analytics tools: the `insights` views (db/insights/views.sql.erb, Analytics::Views), the same ones the analytics plans read. Every view carries a
# random person_id, never a users.id, name, email, Slack id, time zone or free text, and staff, simulated players and testers are already left out.
module AdminMcp::Tools::Analytics
  TIMEOUT_MS = 10_000
  LOCK_TIMEOUT_MS = 2_000
  MAX_ROWS = 500
  # A longer text in one cell is cut, and says how long it was.
  MAX_CELL_CHARS = 2_000
  # A larger row stops the query, so a `repeat('x', 1e9)` never reaches this process.
  MAX_ROW_BYTES = 256_000
  TOO_LARGE = "mcp_row_too_large".freeze
  # The read-only role `rake insights:reader_role` makes. When the app's login may take it, query_sql runs as it.
  READER_ROLE = "insights_reader".freeze

  # The table of what's there to ask, and how.
  class DescribeSchema < AdminMcp::Tool
    reads "describe_schema", "Describe the analytics views",
          "Lists the views in the insights schema that query_sql can read, with each column and its type. A person is person_id (random, not a user id); " \
          "staff, simulated players and testers are already left out; dates named local_date are the player's own day. Read this before query_sql."

    def self.run(_args, _caller)
      columns = Analytics::Views.columns.group_by(&:first)
      { schema: AdminMcp::SqlGuard::SCHEMA, note: "Name a view bare (ships) or as insights.ships. Nothing outside this schema is readable.",
        views: columns.map { |view, rows| { name: view, columns: rows.map { |_, name, type| { name: name, type: type } } } } }
    end
  end

  # One read-only SELECT over the views.
  class QuerySql < AdminMcp::Tool
    reads "query_sql", "Run a read-only SQL query",
          "Runs one PostgreSQL SELECT (or WITH, VALUES, TABLE) over the insights views, in a READ ONLY transaction with a #{TIMEOUT_MS / 1000} s " \
          "limit and at most #{MAX_ROWS} rows. Writes, several statements, other schemas, system catalogs and some functions are refused. " \
          "Answers { columns, rows, row_count, truncated }. Run describe_schema first, and prefer the typed tools (find_ships, metrics, funnel) when one fits.",
          { sql: { type: "string", maxLength: AdminMcp::SqlGuard::MAX_SQL_CHARS, description: "One SELECT statement." },
            max_rows: { type: "integer", minimum: 1, maximum: MAX_ROWS, description: "At most this many rows. Default #{MAX_ROWS}." } },
          required: %w[sql]

    # The audit row holds a fingerprint of the query and its length, not its text. The fingerprint is the first 60 bits of its SHA-256 as a number
    # (`fingerprint`): the audit trail refuses a text value with a long run of digits, which a hex digest often has.
    def self.audit_extra(args)
      sql = args[:sql]
      sql.is_a?(String) ? { "sql_hash" => fingerprint(sql), "sql_length" => sql.length } : {}
    end

    def self.fingerprint(sql) = Digest::SHA256.hexdigest(sql)[0, 15].to_i(16)

    def self.run(args, _caller)
      connection = ActiveRecord::Base.connection
      schemas = connection.select_values("select nspname from pg_namespace")
      text = AdminMcp::SqlGuard.check(args[:sql], schemas: schemas)
      cap = (args[:max_rows] || MAX_ROWS).clamp(1, MAX_ROWS)
      # A row over MAX_ROW_BYTES stops the query with the error TOO_LARGE names.
      wrapped = "select * from (select * from (\n#{text}\n) as mcp_query limit #{cap + 1}) as mcp_capped " \
                "where case when pg_column_size(mcp_capped.*) > #{MAX_ROW_BYTES} then ('#{TOO_LARGE}' || pg_column_size(mcp_capped.*))::int else 1 end = 1"
      result = read_only(connection) { connection.exec_query(wrapped) }
      rows = result.cast_values.first(cap)
      rows = rows.map { |row| Array(result.columns.one? ? [ row ] : row).map { cell(it) } }
      { columns: result.columns, rows: rows, row_count: rows.size, truncated: result.rows.size > cap }
    rescue ActiveRecord::QueryCanceled
      raise
    rescue ActiveRecord::StatementInvalid => error
      raise AdminMcp::Refused, "A row is larger than #{MAX_ROW_BYTES / 1000} KB. Select fewer columns, or cut long ones with left()." if error.message.include?(TOO_LARGE)

      raise AdminMcp::Refused, "PostgreSQL refused the query: #{error.cause&.message&.lines&.first&.strip || error.message.lines.first.strip}"
    end

    # Runs the block in a transaction that is read only and sees only insights (as the insights_reader role where the login may take it), then rolls
    # it back, so a setting made here never outlives the call (also inside a test's transaction).
    def self.read_only(connection)
      answer = nil
      connection.transaction(requires_new: true) do
        connection.execute("set local transaction_read_only = on")
        connection.execute("set local statement_timeout = #{TIMEOUT_MS}")
        connection.execute("set local lock_timeout = #{LOCK_TIMEOUT_MS}")
        connection.execute("set local search_path = #{AdminMcp::SqlGuard::SCHEMA}")
        connection.execute("set local role #{READER_ROLE}") if reader_role?(connection)
        answer = yield
        raise ActiveRecord::Rollback
      end
      answer
    end

    def self.reader_role?(connection)
      connection.select_value("select pg_has_role(current_user, oid, 'MEMBER') from pg_roles where rolname = #{connection.quote(READER_ROLE)}") == true
    end

    # A cell as JSON can carry it: long text cut, dates as ISO text.
    def self.cell(value)
      case value
      when Time, DateTime, ActiveSupport::TimeWithZone then value.iso8601
      when BigDecimal then value.to_f
      when String then value.length > MAX_CELL_CHARS ? "#{value.first(MAX_CELL_CHARS)}... <#{value.length} characters>" : value
      when Hash, Array then (json = value.to_json).length > MAX_CELL_CHARS ? "#{json.first(MAX_CELL_CHARS)}... <#{json.length} characters of JSON>" : value
      else value
      end
    end
  end

  # The participant funnel (ParticipantFunnel), numbers only.
  class Funnel < AdminMcp::Tool
    reads "funnel", "The participant funnel",
          "The participant funnel from the insights views (ParticipantFunnel): nested (each step counts only people who reached every step before it) and " \
          "ever reached (each step on its own, with the median time from the step before). since and until (YYYY-MM-DD, inclusive) pick sign-up dates; " \
          "cohort a referral source key, or direct. A part of the population under 5 people shows as \"<5\". Numbers only.",
          { since: { type: "string", description: "First sign-up date, YYYY-MM-DD." }, until: { type: "string", description: "Last sign-up date, YYYY-MM-DD." },
            cohort: { type: "string", maxLength: 60, description: "A referral source key, or direct." } }

    def self.run(args, _caller)
      cohort = text(args[:cohort], max: 60).presence
      ParticipantFunnel.run(since: AdminMcp::Tools::Orders::ListQuests.date(args[:since]), until: AdminMcp::Tools::Orders::ListQuests.date(args[:until]),
                            cohort: cohort == "direct" ? :direct : cohort)
    end
  end
end
