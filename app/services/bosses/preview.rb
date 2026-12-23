module Bosses
  # The lighter segment on the boss's health bar: the damage everybody's UNSHIPPED hours would deal if they were all shipped right now, at the
  # multiplier a ship gets right now, capped at what the boss has left. A glimpse of what the community is holding back, not a promise.
  #
  #   Bosses::Preview.call(boss, now: now)   # => Result(hp_seconds:, percent:, projects:, would_defeat:), or nil when there is nothing to show
  #   Bosses::Preview.forget(boss)           # a ship just moved hours onto a boss: the next broadcast must not count them twice
  #
  # WHICH HOURS: what pressing Ship would put on a ship, project by project, so the bar and the button agree (it mirrors Ships::Window and
  # Ships::Submit; the parity test in preview_test.rb keeps the SQL honest). Hours coded and not yet on a submitted or approved ship: for each
  # Hackatime name linked to the project, the owner's ledger entries from the later of their first counted date and `ships.project_time_from`, and only
  # dates AFTER the last window end of any counting ship that covers that name (plus that date's rows recorded after the ship was submitted) (a legacy ship with no names covers the names linked to its own
  # project). Dates whose net total is not positive do not count. A rejected, withdrawn or draft ship gives its window back, so its hours count (except a ship rejected: `hours_spent`).
  # Only projects that could be shipped now: active, linked to Hackatime, any net time (there is no minimum), no ship waiting for review, and no changes-needed ship whose boss had already fallen (`boss_counted`: its hours go out again but deal no damage,
  # so the bar leaves the project out rather than promise damage that will not happen; a draft does not block), and a real participant as owner (not staff, a simulated player or a listed tester: Analytics::Exclusion).
  # A project waiting for review is ignored, never summed.
  #
  # PRIVACY: one aggregate (seconds and a project count) over everybody, never a row per person: no name, id or per-person figure is read, cached or
  # sent. There is NO minimum number of players (owner decision, 2026-12-02: Hackatime's coding leaderboards are public anyway), so while one
  # player is the only contributor, their unshipped hours can be read off the bar. That is a conscious choice. The cached value is those two integers.
  #
  # DEVELOPMENT DEMO: the event simulator's players are never counted above (they are not real participants), so the bar could not be shown from the
  # simulator while developing. In development, against a database on this machine only (`simulated_counted?`), the minutes a simulated player coded
  # today (DevSimulator::Players writes them with no Hackatime name) are added as that player's one unshipped project. Everything else is the same:
  # the same cache, the same query for real people, which is untouched. In production, and in development against a remote database, simulated
  # players stay excluded.
  #
  # COST: one SQL query, shared by every viewer and cached for `boss.preview.cache_seconds` under a key per boss (never per viewer), with
  # `race_condition_ttl` so a stampede recomputes once. Nothing here may fail a page or a broadcast: an error (or a query that runs past
  # QUERY_TIMEOUT) is logged by class and gives nil.
  module Preview
    Result = Data.define(:hp_seconds, :percent, :projects, :would_defeat)

    # How long a recompute may keep serving the old figure to everyone else while it runs.
    RACE_TTL = 10.seconds

    # The longest the aggregate may run; the bar is a nicety, so a slow database gets no segment rather than a slow page.
    QUERY_TIMEOUT = "3s".freeze

    # Where the "measured people only" condition goes (after the binds, so a uid is never read as a bind name; same trick as AdminMetrics).
    MEASURED = "/*measured*/".freeze

    # Where the "a project with a ship waiting, or one sent back after its boss fell, is left out" conditions go. The boss bar leaves those projects
    # out (a ship is already on its way, or no damage would follow); Hours::Stages, which wants every hour that is on no ship, takes them out of
    # the query (`blocked: false`), so a waiting ship's later hours still count there.
    BLOCKERS_MARK = "/*blockers*/".freeze
    FLOORS_MARK = "/*FLOORS*/".freeze
    RANGES_MARK = "/*RANGES*/".freeze
    BLOCKERS = <<~SQL.squish.freeze
      AND NOT EXISTS (SELECT 1 FROM ships open_ships WHERE open_ships.project_id = projects.id AND open_ships.status = 'submitted')
      AND NOT EXISTS (SELECT 1 FROM ships counted WHERE counted.project_id = projects.id AND counted.status = 'changes_needed' AND counted.boss_counted)
    SQL

    # `links` is every Hackatime name of an active project that could take a ship, with its owner's first counted date. `covered` is the last
    # date of a counting ship per name, with `cut`, when the latest of those ships was submitted: that date's rows recorded after it are free again (Ships::Window). `daily` is the net seconds per project and date after those cutoffs, positive days only (as Window
    # sums them). `per_project` keeps the projects with any net time. A staff member's simulated time (HourEntry.staff_simulation) is
    # left out even if they stop being staff before it is reset.
    SQL = <<~SQL.squish.freeze
      WITH links AS (
        SELECT hackatime_links.project_id, projects.user_id, hackatime_links.hackatime_project AS name,
               GREATEST(users.signed_up_on - CAST(:days_before AS integer), CAST(:project_time_from AS date),
                        /*FLOORS*/) AS first_date
        FROM hackatime_links
        JOIN projects ON projects.id = hackatime_links.project_id
        JOIN users ON users.id = projects.user_id
        WHERE #{MEASURED}#{BLOCKERS_MARK}
      ),
      covered_end AS (
        SELECT links.project_id, links.name, MAX(ships.window_end_date) AS until_date
        FROM links
        JOIN ships ON ships.user_id = links.user_id AND (ships.status IN ('submitted', 'approved', 'rejected') OR ships.hours_spent)
                  AND (links.name = ANY (ships.hackatime_projects)
                       OR (cardinality(ships.hackatime_projects) = 0 AND ships.project_id = links.project_id))
        GROUP BY links.project_id, links.name
      ),
      covered AS (
        SELECT covered_end.project_id, covered_end.name, covered_end.until_date,
               (SELECT CASE WHEN COUNT(*) = COUNT(last_ships.submitted_at) THEN MAX(last_ships.submitted_at) END
                FROM links last_links JOIN ships last_ships ON last_ships.user_id = last_links.user_id
                 AND (last_ships.status IN ('submitted', 'approved', 'rejected') OR last_ships.hours_spent)
                 AND last_ships.window_end_date = covered_end.until_date
                 AND (last_links.name = ANY (last_ships.hackatime_projects)
                      OR (cardinality(last_ships.hackatime_projects) = 0 AND last_ships.project_id = last_links.project_id))
                WHERE last_links.project_id = covered_end.project_id AND last_links.name = covered_end.name) AS cut
        FROM covered_end
      ),
      daily AS (
        SELECT links.project_id, links.user_id, hour_entries.local_date, SUM(hour_entries.seconds) AS seconds
        FROM links
        JOIN hour_entries ON hour_entries.user_id = links.user_id AND hour_entries.hackatime_project = links.name
                         AND hour_entries.local_date >= links.first_date
                         AND (hour_entries.created_by IS NULL OR hour_entries.created_by NOT LIKE :staff_simulation)
        LEFT JOIN covered ON covered.project_id = links.project_id AND covered.name = links.name
        WHERE (covered.until_date IS NULL OR hour_entries.local_date > covered.until_date
           OR (hour_entries.local_date = covered.until_date AND hour_entries.recorded_at > covered.cut))
           /*RANGES*/
        GROUP BY links.project_id, links.user_id, hour_entries.local_date
        HAVING SUM(hour_entries.seconds) > 0
      ),
      per_project AS (
        SELECT project_id, user_id, SUM(seconds) AS seconds FROM daily GROUP BY project_id, user_id HAVING SUM(seconds) > 0
      )
      SELECT COALESCE(SUM(seconds), 0)::bigint AS total_seconds, COUNT(*)::bigint AS projects FROM per_project
    SQL

    # Development demo only (see above): a simulated player's minutes of the last two days with no Hackatime name, per player.
    SIMULATED_SQL = <<~SQL.squish.freeze
      SELECT COALESCE(SUM(seconds), 0)::bigint AS total_seconds, COUNT(*)::bigint AS players FROM (
        SELECT SUM(hour_entries.seconds) AS seconds FROM hour_entries JOIN users ON users.id = hour_entries.user_id
        WHERE users.hca_uid LIKE :prefix AND hour_entries.hackatime_project IS NULL AND hour_entries.local_date >= CURRENT_DATE - 1
        GROUP BY hour_entries.user_id HAVING SUM(hour_entries.seconds) > 0
      ) per_player
    SQL

    module_function

    # What the bar shows for `boss` at `now`, or nil: nothing to show or an error. `damage` (HP-seconds
    # already dealt) and `multiplier_milli` are what the caller already has (the presenter reads both anyway); they are looked up when left out.
    def call(boss, now: Time.current, damage: nil, multiplier_milli: nil, config: Config.current)
      seconds, projects = totals(boss, config)
      return if seconds <= 0

      damage ||= Damage.for(boss)
      multiplier_milli ||= Multiplier.for(boss, at: now)
      result(boss, seconds, projects, damage: damage, multiplier_milli: multiplier_milli)
    rescue StandardError => error
      Rails.logger.error("bosses.preview failed error=#{error.class}")
      nil
    end

    # [net unshipped seconds, projects they are spread over]: the one aggregate query, cached for everybody. A failure is
    # not cached.
    def totals(boss, config = Config.current)
      Rails.cache.fetch(cache_key(boss), expires_in: config.preview.cache_seconds.seconds, race_condition_ttl: RACE_TTL) { query }
    end

    # Forgets the shared figure (a boss or a boss id): the next reader recomputes. Never raises.
    def forget(boss)
      Rails.cache.delete(cache_key(boss))
    rescue StandardError => error
      Rails.logger.error("bosses.preview forget failed error=#{error.class}")
      nil
    end

    def cache_key(boss) = "bosses/preview/#{boss.respond_to?(:id) ? boss.id : boss}"

    # The aggregate, straight from the database (public so the parity test can run it without the cache): [seconds, projects], integers.
    # In development against a local database it also holds the simulated players' minutes (see DEVELOPMENT DEMO above); nowhere else.
    def query
      seconds, projects = real_totals
      return [ seconds, projects ] unless simulated_counted?

      extra_seconds, extra_players = simulated_totals
      [ seconds + extra_seconds, projects + extra_players ]
    end

    # Whether the simulator's players count: development only, and only for a database on this machine (the simulator refuses any other).
    def simulated_counted? = Rails.env.development? && DevSimulator.local_database?

    # What the real people hold: the aggregate query, as [seconds, projects]. Runs under a statement timeout of its own (put back afterwards,
    # so the caller's transaction, if any, is not left with it).
    def real_totals
      connection = ApplicationRecord.connection
      sql = sql_for(Ships::Config.current, Hours::Config.current)
      row = ApplicationRecord.transaction(requires_new: true) do
        previous = connection.select_value("SHOW statement_timeout")
        connection.execute("SET LOCAL statement_timeout = #{connection.quote(QUERY_TIMEOUT)}")
        connection.select_one(sql).tap { connection.execute("SET LOCAL statement_timeout = #{connection.quote(previous)}") }
      end
      [ row.fetch("total_seconds").to_i, row.fetch("projects").to_i ]
    end

    # The simulated players' coded-today minutes, one project each: [seconds, players]. Any player with time coded counts (a ship has no minimum).
    def simulated_totals
      sql = ApplicationRecord.sanitize_sql_array([ SIMULATED_SQL, { prefix: "#{DevSimulator::UID_PREFIX}%" } ])
      row = ApplicationRecord.connection.select_one(sql)
      [ row.fetch("total_seconds").to_i, row.fetch("players").to_i ]
    end

    # The aggregate as SQL text; public so Hours::Stages can run the same query (`blocked: false`, see BLOCKERS).
    def sql_for(ships_config, hours_config, blocked: true)
      bound = ApplicationRecord.sanitize_sql_array([ SQL, { days_before: hours_config.days_before_signup_counted, project_time_from: ships_config.project_time_from,
                                                            staff_simulation: HourEntry::STAFF_SIMULATION_LIKE } ])
      bound.sub(FLOORS_MARK) { floors_sql }.sub(RANGES_MARK) { ranges_sql }.sub(BLOCKERS_MARK) { blocked ? " #{BLOCKERS}" : "" }.sub(MEASURED) { Analytics::Exclusion.included_sql("users") }
    end

    # The latest standing cutoff of the name (HackatimeNameFloor, flag `double_claim_floor`) as one more lower bound of the first counted date, mirroring Ships::Window.
    # With the flag off, or the table not there yet, the text does not mention the table at all (even a `WHERE FALSE` fails on a missing one).
    def floors_sql
      return "NULL" unless HackatimeNameFloor.enabled? && HackatimeNameFloor.table_ready?

      "(SELECT MAX(floors.cutoff_date) + #{HackatimeNameFloor::DAYS_AFTER_CUTOFF.to_i} FROM hackatime_name_floors floors WHERE floors.user_id = projects.user_id " \
        "AND floors.hackatime_project = hackatime_links.hackatime_project AND floors.lifted_at IS NULL)"
    end

    # Days another program already counted on a name (HackatimeNameRange, flag `trim_shipped_elsewhere`), left out of the ledger rows, as Ships::Window does. Nothing at all
    # (not even the table's name) with the flag off or the table missing.
    def ranges_sql
      return "" unless HackatimeNameFloor.enabled? && HackatimeNameRange.enabled? && HackatimeNameRange.table_ready?

      "AND NOT EXISTS (SELECT 1 FROM hackatime_name_ranges skipped WHERE skipped.user_id = links.user_id AND skipped.hackatime_project = links.name AND skipped.lifted_at IS NULL " \
        "AND hour_entries.local_date BETWEEN skipped.from_date AND skipped.to_date)"
    end

    # The unshipped hours as damage: times the multiplier, floored, then capped at the health left. The percent is the difference of two floors,
    # so the bar never claims progress it has not made and the two segments never add up to more than 100.
    def result(boss, seconds, projects, damage:, multiplier_milli:)
      remaining = BossMath.remaining(damage, boss.hp_seconds)
      weighted = seconds * multiplier_milli / 1000
      capped = [ weighted, remaining ].min
      would_defeat = weighted >= remaining
      return if capped <= 0 || (!would_defeat && BossMath.to_hp(capped).zero?)

      percent = BossMath.percent(damage + capped, boss.hp_seconds) - BossMath.percent(damage, boss.hp_seconds)
      Result.new(hp_seconds: capped, percent: percent, projects: projects, would_defeat: would_defeat)
    end
    private_class_method :result, :real_totals, :simulated_totals
  end
end
