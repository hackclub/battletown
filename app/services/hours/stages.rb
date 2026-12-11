module Hours
  # Every counted hour by the stage it is in, for the admin dashboard's Hours section. Counted means coded on a Hackatime project linked to a
  # Battletown project (HourEntry.counted_toward_play; coding on an unlinked project is on no ship and in no stage). A second is in ONE stage:
  #
  #   approved   approved_seconds of approved ships.
  #   pending    coded_seconds of ships still waiting for a review (submitted), plus those of a ship sent back for changes after its boss had
  #              fallen (changes_needed with hours_spent: Ships::Window keeps that window spoken for, so the time is neither free nor cut).
  #              Any other changes_needed ship gave its window back (Ships::Window), so its hours are unshipped again, not pending.
  #   unshipped  the time Ships::Window would put on a ship from each active (not archived) linked project right now. Bosses::Preview
  #              runs the same rules as one SQL aggregate (its parity test pins it to Ships::Window); here it runs without the boss bar's
  #              exceptions, so a project with a ship waiting still counts the hours coded after that ship.
  #   cut        not a stage: claimed time a review did not approve. `deflated` is coded minus approved on approved ships, `rejected`
  #              is the coded time of rejected ships. Those hours stay on their ship (Ships::Window never frees them), so
  #              approved + deflated + pending + rejected + unshipped is everything counted.
  #
  # Staff, simulated players and listed testers are left out (User.analytics_included, the same as the rest of /admin). Seconds only: no person, no
  # project, no ship is read out of here.
  module Stages
    Result = Data.define(:approved, :pending, :unshipped, :deflated, :rejected, :projects) do
      # The three stages the table shows; the cut hours are the line under it.
      def total = approved + pending + unshipped
      def cut = deflated + rejected
    end

    SHIPS_SQL = <<~SQL.squish.freeze
      SELECT
        COALESCE(SUM(approved_seconds) FILTER (WHERE status = 'approved'), 0)::bigint AS approved,
        COALESCE(SUM(GREATEST(coded_seconds - approved_seconds, 0)) FILTER (WHERE status = 'approved'), 0)::bigint AS deflated,
        COALESCE(SUM(coded_seconds) FILTER (WHERE status = 'submitted' OR (status = 'changes_needed' AND hours_spent)), 0)::bigint AS pending,
        COALESCE(SUM(coded_seconds) FILTER (WHERE status = 'rejected'), 0)::bigint AS rejected
      FROM ships
    SQL

    # The longest the unshipped aggregate may run, as for the boss bar's: the admin cache catches the error and the page keeps its old numbers.
    QUERY_TIMEOUT = "10s".freeze

    module_function

    def call
      row = ApplicationRecord.connection.select_one("#{SHIPS_SQL} WHERE ships.user_id IN (#{User.analytics_included.select(:id).to_sql})")
      unshipped, projects = unshipped_totals
      Result.new(approved: row.fetch("approved").to_i, pending: row.fetch("pending").to_i, unshipped: unshipped,
                 deflated: row.fetch("deflated").to_i, rejected: row.fetch("rejected").to_i, projects: projects)
    end

    # [seconds, projects] that Ships::Window would put on a ship now, over everyone measured.
    def unshipped_totals
      connection = ApplicationRecord.connection
      sql = Bosses::Preview.sql_for(Ships::Config.current, Hours::Config.current, blocked: false)
      row = ApplicationRecord.transaction(requires_new: true) do
        previous = connection.select_value("SHOW statement_timeout")
        connection.execute("SET LOCAL statement_timeout = #{connection.quote(QUERY_TIMEOUT)}")
        connection.select_one(sql).tap { connection.execute("SET LOCAL statement_timeout = #{connection.quote(previous)}") }
      end
      [ row.fetch("total_seconds").to_i, row.fetch("projects").to_i ]
    end
    private_class_method :unshipped_totals
  end
end
