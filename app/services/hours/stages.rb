module Hours
  # Every counted hour by the stage it is in, for the admin dashboard's Hours section. Counted means coded on a Hackatime project linked to a
  # Battletown project (HourEntry.counted_toward_play; coding on an unlinked project is on no ship and in no stage). A second is in ONE stage:
  #
  #   approved   approved_seconds of approved ships.
  #   pending    coded_seconds of ships still waiting for a review (submitted), plus those of a ship sent back for changes after its boss had
  #              fallen (changes_needed with hours_spent: Ships::Window keeps that window spoken for, so the time is neither free nor cut).
  #              Any other changes_needed ship gave its window back (Ships::Window), so its hours are unshipped again, not pending.
  #   unshipped  the time Ships::Window would put on a ship from each linked project right now. Bosses::Preview
  #              runs the same rules as one SQL aggregate (its parity test pins it to Ships::Window); here it runs without the boss bar's
  #              exceptions, so a project with a ship waiting still counts the hours coded after that ship.
  #   cut        not a stage: claimed time a review did not approve. `deflated` is coded minus approved on approved ships, `rejected`
  #              is the coded time of rejected ships. Those hours stay on their ship (Ships::Window never frees them), so
  #              approved + deflated + pending + rejected + unshipped + elsewhere is everything counted.
  #   elsewhere  not a stage either: time another program already approved for the same work (HackatimeNameFloor, flag `double_claim_floor`). A cutoff leaves
  #              it off every ship and out of `unshipped`, so without this line the hours would add up to less than what was coded. Time already held by a ship
  #              is not counted twice.
  #
  # Staff, simulated players and listed testers are left out (User.analytics_included, the same as the rest of /admin). Seconds only: no person, no
  # project, no ship is read out of here.
  module Stages
    Result = Data.define(:approved, :pending, :unshipped, :deflated, :rejected, :elsewhere, :projects) do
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

    # Ledger time on a floored name, before its first counted date, that no ship holds (a ship's own seconds per date are the key of `daily_seconds`).
    ELSEWHERE_SQL = <<~SQL.squish.freeze
      WITH floors AS (
        SELECT user_id, hackatime_project, MAX(cutoff_date) + :floor_days AS from_date FROM hackatime_name_floors WHERE lifted_at IS NULL GROUP BY user_id, hackatime_project
      )
      SELECT COALESCE(SUM(GREATEST(day_net, 0)), 0)::bigint AS seconds FROM (
        SELECT he.user_id, he.hackatime_project, he.local_date, SUM(he.seconds) AS day_net
        FROM hour_entries he
        JOIN floors ON floors.user_id = he.user_id AND floors.hackatime_project = he.hackatime_project
        JOIN users ON users.id = he.user_id
        WHERE he.local_date < floors.from_date
          AND he.local_date >= GREATEST(users.signed_up_on - CAST(:days_before AS integer), CAST(:project_time_from AS date))
          AND /*COUNTED*/ AND he.user_id IN (/*INCLUDED*/)
        GROUP BY he.user_id, he.hackatime_project, he.local_date
      ) day_totals
      WHERE NOT EXISTS (
        SELECT 1 FROM ships WHERE ships.user_id = day_totals.user_id AND ships.hackatime_projects @> ARRAY[day_totals.hackatime_project]::varchar[]
          AND (ships.status IN ('submitted', 'approved', 'rejected') OR (ships.status = 'changes_needed' AND ships.hours_spent))
          AND ships.daily_seconds ? day_totals.local_date::text
      )
    SQL

    # The longest the unshipped aggregate may run, as for the boss bar's: the admin cache catches the error and the page keeps its old numbers.
    QUERY_TIMEOUT = "10s".freeze

    module_function

    def call
      row = ApplicationRecord.connection.select_one("#{SHIPS_SQL} WHERE ships.user_id IN (#{User.analytics_included.select(:id).to_sql})")
      unshipped, projects = unshipped_totals
      Result.new(approved: row.fetch("approved").to_i, pending: row.fetch("pending").to_i, unshipped: unshipped,
                 deflated: row.fetch("deflated").to_i, rejected: row.fetch("rejected").to_i, elsewhere: elsewhere_seconds, projects: projects)
    end

    # 0 with the flag off or the table missing: nothing here may mention the table then.
    def elsewhere_seconds
      return 0 unless HackatimeNameFloor.enabled? && HackatimeNameFloor.table_ready?

      sql = ApplicationRecord.sanitize_sql_array([ ELSEWHERE_SQL, { floor_days: HackatimeNameFloor::DAYS_AFTER_CUTOFF.to_i, days_before: Hours::Config.current.days_before_signup_counted,
                                                                    project_time_from: Ships::Config.current.project_time_from } ])
      sql = sql.sub("/*COUNTED*/") { HourEntry.counted_toward_play_sql("he") }.sub("/*INCLUDED*/") { User.analytics_included.select(:id).to_sql }
      ApplicationRecord.connection.select_value(sql).to_i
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
    private_class_method :unshipped_totals, :elsewhere_seconds
  end
end
