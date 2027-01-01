# The one onboarding funnel for /admin/funnel: how far people get from the landing page to their first purchase, where they drop out, and how long
# the first milestones take. It replaces the old all-time funnel on /admin/metrics and the by-onboarding-step funnel on /admin.
#
# Counts only, never a name, email, Slack id or uid. Staff, simulated players and the testers in ANALYTICS_EXCLUDE_HCA_UIDS are left out
# (Analytics::Exclusion.included_sql), as in AdminMetrics.
#
# Two kinds of row, in one list:
#  * Before sign-up (kind :visitor): distinct VISITORS, read from the anonymous analytics events (landing_viewed, onboarding_step_viewed,
#    onboarding_step_completed). A visitor is the visit's random token in the session cookie (Analytics::Visitor), so one browser sitting counts once
#    per step; once they sign in, their visits belong to their account, so a person who came back in a second sitting after signing in is still
#    one person (key: the user when the visit has one, else the visit). A visitor who never signs in and returns after 30 idle minutes counts again.
#  * From sign-up on (kind :player): distinct PLAYERS, read from the product tables, so it also covers everyone who signed up before any event existed.
#
# A true cohort: a step counts only people who also reached every step before it, so no step is ever larger than the one before. Players who signed
# up without passing the sign-up page (the hours ledger and orders know them, the visitor events do not: Crescent referrals, accounts made before
# tracking, direct links) are not in the river. They are counted apart as Result#other_route ("joined another way"), and every player step after
# sign-up counts only the people who came down the river. The drop-off on a row is what the step before it had that this one did not.
#
# Cohort: pass `week:` (the Friday a Game::Weeks week starts on) to count only that week. Players: users.signed_up_on (the player's own local date).
# Visitors: the start of their visit, on the same Eastern-date weeks (AdminClock). nil means all time.
#
# "First coded day" is a day with at least the 15-minute streak threshold in the hours ledger, from the day the player signed up (the same rule as
# AdminMetrics). Whether Hackatime hours from projects the player has not linked count is one switch: CODED_DAY_LINKED_ONLY below (or `linked_only:`).
class OnboardingFunnel
  # Coded time counts only Hackatime projects the player has linked to a Battletown project (Armand, 2026-12-02 and 2026-12-11), admin figures
  # included. true = a Hackatime row counts only when its project is linked (HourEntry.counted_toward_play_sql, the same rule as the "Coded, never
  # shipped" list in AdminOverview); false = every Hackatime row counts. Manual and adjustment rows always count.
  CODED_DAY_LINKED_ONLY = true

  WEEKS = 12

  Step = Data.define(:key, :label, :kind, :count, :percent, :lost, :lost_percent, :biggest_drop)
  # value: seconds, or whole days when unit is :days; nil when nobody got there
  Median = Data.define(:key, :label, :value, :people, :unit)
  # Cached by AdminCache: bump AdminCache::VERSION whenever this struct's members change, or a cached older Result cannot be read back.
  Result = Data.define(:week, :weeks, :steps, :medians, :linked_only, :today, :other_route)

  # Visitor steps: key, label, SQL for "this event row is that step".
  VISITOR_STEPS = [
    [ :visited, "Visited the landing page or started onboarding", "(e.name = 'landing_viewed' OR e.name = 'onboarding_step_viewed')" ],
    [ :age, "Started onboarding (the age question)", "(e.name = 'onboarding_step_viewed' AND e.props->>'step' = 'age')" ],
    [ :prize, "Picked a prize", "(e.name = 'onboarding_step_completed' AND e.props->>'step' = 'prize')" ],
    [ :schedule, "Set a schedule", "(e.name = 'onboarding_step_completed' AND e.props->>'step' = 'schedule')" ],
    [ :signup, "Reached sign-up", "(e.name = 'onboarding_step_viewed' AND e.props->>'step' = 'signup')" ]
  ].freeze

  PLAYER_STEPS = {
    signed_up: "Signed up",
    onboarded: "Finished onboarding",
    hackatime: "Connected Hackatime",
    coded: "First coded day",
    shipped: "First ship submitted",
    approved: "First ship approved",
    purchased: "First purchase"
  }.freeze

  KEYS = (VISITOR_STEPS.map(&:first) + PLAYER_STEPS.keys).freeze

  def self.call(week: nil, today: Time.current.utc.to_date, minimum_seconds: Game::Config.current.quick_seconds, linked_only: CODED_DAY_LINKED_ONLY)
    new(week: week, today: today, minimum_seconds: minimum_seconds, linked_only: linked_only).call
  end

  # The weeks a cohort can be picked from, newest first.
  def self.weeks(today: Time.current.utc.to_date) = Game::Weeks.recent(WEEKS, today: today).reverse

  # The week starting on this date string, if it is one of the pickable weeks; nil (all time) otherwise.
  def self.week_for(value, today: Time.current.utc.to_date)
    start = Date.iso8601(value.to_s)
    weeks(today: today).find { |week| week.starts_on == start }
  rescue Date::Error
    nil
  end

  def initialize(week:, today:, minimum_seconds:, linked_only:)
    @week = week
    @today = today
    @minimum = Integer(minimum_seconds)
    @linked_only = linked_only
    @days_before = Hours::Config.current.days_before_signup_counted
  end

  def call
    Result.new(week: @week, weeks: self.class.weeks(today: @today), steps: steps, medians: medians, linked_only: @linked_only, today: @today,
                other_route: other_route)
  end

  private

  def steps
    counts = visitor_counts.merge(player_counts)
    first = counts.fetch(KEYS.first)
    labels = VISITOR_STEPS.to_h { |key, label, _| [ key, label ] }.merge(PLAYER_STEPS)
    kinds = VISITOR_STEPS.to_h { |key, _, _| [ key, :visitor ] }.merge(PLAYER_STEPS.to_h { |key, _| [ key, :player ] })
    rows = KEYS.each_with_index.map do |key, index|
      count = counts.fetch(key)
      previous = index.zero? ? nil : counts.fetch(KEYS[index - 1])
      lost = previous ? [ previous - count, 0 ].max : 0
      Step.new(key: key, label: labels.fetch(key), kind: kinds.fetch(key), count: count, percent: percent(count, first), lost: lost,
               lost_percent: previous.to_i.positive? ? percent(lost, previous) : 0.0, biggest_drop: false)
    end
    # The biggest drop is where the most people were lost (the first such step on a tie): a share of a handful of people is not the drop to look at.
    worst = rows.select { |row| row.lost.positive? }.max_by(&:lost)
    worst ? rows.map { |row| row.equal?(worst) ? row.with(biggest_drop: true) : row } : rows
  end

  def percent(count, total) = total.to_i.zero? ? 0.0 : (count * 100.0 / total).round(1)

  # ---- Visitors (before sign-up) ----

  # The person's own flags: did they ever do each visitor step. The person key is the account once the visit has one, so two sittings of one player
  # are one; `uid` is that account (nil for someone who never signed in). Uses :from and :to when a week is picked.
  def people_sql
    flags = VISITOR_STEPS.map { |key, _, condition| "bool_or(#{condition}) AS #{key}" }
    cohort = @week ? "AND v.started_at >= :from AND v.started_at < :to" : ""
    <<~SQL.squish
      SELECT COALESCE('u' || v.user_id, 'v' || v.id) AS person, MAX(v.user_id) AS uid, #{flags.join(', ')}
      FROM analytics_events e
      JOIN analytics_visits v ON v.id = e.visit_id
      LEFT JOIN users u ON u.id = v.user_id
      WHERE e.name IN ('landing_viewed', 'onboarding_step_viewed', 'onboarding_step_completed')
        AND (u.id IS NULL OR #{VISITOR_MEASURED})
        #{cohort}
      GROUP BY 1
    SQL
  end

  # Each step's test is its own flag AND every flag before it, so the counts only ever shrink.
  def cascade(upto)
    VISITOR_STEPS.first(upto + 1).map { |key, _, _| key.to_s }.join(" AND ")
  end

  # The accounts that came down the whole visitor river (through the sign-up page): the only players the funnel counts.
  def river_users_sql
    "SELECT uid FROM (#{people_sql}) people WHERE uid IS NOT NULL AND #{cascade(VISITOR_STEPS.size - 1)}"
  end

  def visitor_counts
    selects = VISITOR_STEPS.each_with_index.map { |(key, _, _), index| "COUNT(*) FILTER (WHERE #{cascade(index)}) AS #{key}" }
    row = select("SELECT #{selects.join(', ')} FROM (#{people_sql}) people", **window).first
    VISITOR_STEPS.to_h { |key, _, _| [ key, row[key.to_s].to_i ] }
  end

  # The week as instants on the admin clock (Eastern midnight Friday to Eastern midnight Friday), the same days as the players' signed_up_on.
  def window = @week ? { from: AdminClock.window(@week.starts_on).begin, to: AdminClock.window(@week.starts_on + 7).begin } : {}

  # ---- Players (from sign-up) ----

  # Where Analytics::Exclusion.included_sql goes (after the binds, so a uid is never read as a bind name).
  MEASURED = "/*measured*/".freeze
  # The same for the account a visit belongs to, aliased `u` (a visit nobody has signed up on has none, and is never excluded).
  VISITOR_MEASURED = "/*measured_visitor*/".freeze

  # Each player step's own test, per player (the order is PLAYER_STEPS' order).
  def player_flags_sql
    {
      signed_up: "TRUE",
      onboarded: "users.onboarded_at IS NOT NULL",
      hackatime: "(EXISTS (SELECT 1 FROM hackatime_connections WHERE hackatime_connections.user_id = users.id) " \
                 "OR EXISTS (SELECT 1 FROM hour_entries WHERE hour_entries.user_id = users.id AND hour_entries.source = 'hackatime'))",
      coded: "EXISTS (#{coded_days_sql('users')})",
      shipped: "EXISTS (SELECT 1 FROM ships WHERE ships.user_id = users.id AND ships.submitted_at IS NOT NULL)",
      approved: "EXISTS (SELECT 1 FROM ships WHERE ships.user_id = users.id AND ships.status = 'approved')",
      purchased: "EXISTS (SELECT 1 FROM orders WHERE orders.user_id = users.id AND orders.kind = 'purchase' AND orders.status <> 'cancelled')"
    }
  end

  # A player step counts only people who also passed every player step before it (as the visitor steps do), so the order of PLAYER_STEPS is the
  # order of the cascade and no step is ever larger than the one before: someone who connected Hackatime but never finished onboarding is not counted.
  def player_counts
    cohort = @week ? "AND users.signed_up_on BETWEEN :first_day AND :last_day" : ""
    keys = player_flags_sql.keys
    flags = player_flags_sql.map { |key, test| "#{test} AS #{key}" }
    selects = keys.each_with_index.map { |key, index| "COUNT(*) FILTER (WHERE #{keys.first(index + 1).join(' AND ')}) AS #{key}" }
    sql = <<~SQL.squish
      SELECT #{selects.join(', ')} FROM (
        SELECT #{flags.join(', ')} FROM users
        WHERE #{MEASURED} AND users.id IN (#{river_users_sql}) #{cohort}
      ) players
    SQL
    row = select(sql, **cohort_dates).first
    PLAYER_STEPS.to_h { |key, _| [ key, row[key.to_s].to_i ] }
  end

  # The player's days with at least `minimum` seconds in the ledger, from the first counted date (the game's rule), grouped by date.
  def coded_days_sql(users)
    linked = @linked_only ? "AND #{HourEntry.counted_toward_play_sql}" : ""
    <<~SQL.squish
      SELECT hour_entries.local_date FROM hour_entries
      WHERE hour_entries.user_id = #{users}.id AND hour_entries.local_date >= #{users}.signed_up_on - CAST(:days_before AS integer) #{linked}
      GROUP BY hour_entries.local_date HAVING SUM(hour_entries.seconds) >= :minimum
    SQL
  end

  # ---- Medians, over the players of the cohort who reached the milestone ----

  # Median time from sign-up (users.created_at) to the first Hackatime connection and to the first ship sent for review (in seconds), and from
  # the sign-up date to the first coded day (whole days: the ledger only has local dates). People who never got there are left out; `people` says how many did.
  def medians
    cohort = @week ? "AND users.signed_up_on BETWEEN :first_day AND :last_day" : ""
    sql = <<~SQL.squish
      SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY hackatime_seconds) AS hackatime_median, COUNT(hackatime_seconds) AS hackatime_people,
             percentile_cont(0.5) WITHIN GROUP (ORDER BY coded_days) AS coded_median, COUNT(coded_days) AS coded_people,
             percentile_cont(0.5) WITHIN GROUP (ORDER BY ship_seconds) AS ship_median, COUNT(ship_seconds) AS ship_people
      FROM (
        SELECT CASE WHEN first_connected IS NULL THEN NULL ELSE GREATEST(EXTRACT(EPOCH FROM (first_connected - users.created_at)), 0) END AS hackatime_seconds,
               CASE WHEN first_coded IS NULL THEN NULL ELSE GREATEST(first_coded - users.signed_up_on, 0) END AS coded_days,
               CASE WHEN first_ship IS NULL THEN NULL ELSE GREATEST(EXTRACT(EPOCH FROM (first_ship - users.created_at)), 0) END AS ship_seconds
        FROM users
        CROSS JOIN LATERAL (
          SELECT (SELECT MIN(connected_at) FROM hackatime_connections WHERE hackatime_connections.user_id = users.id) AS first_connected,
                 (SELECT MIN(day.local_date) FROM (#{coded_days_sql('users')}) AS day) AS first_coded,
                 (SELECT MIN(ships.submitted_at) FROM ships WHERE ships.user_id = users.id) AS first_ship
        ) AS firsts
        WHERE #{MEASURED} AND users.id IN (#{river_users_sql}) #{cohort}
      ) per_player
    SQL
    row = select(sql, **cohort_dates).first
    [
      Median.new(key: :hackatime, label: "Sign-up to connecting Hackatime", value: number(row["hackatime_median"]), people: row["hackatime_people"].to_i, unit: :seconds),
      Median.new(key: :coded, label: "Sign-up to first coded day", value: days(row["coded_median"]), people: row["coded_people"].to_i, unit: :days),
      Median.new(key: :ship, label: "Sign-up to first ship sent for review", value: number(row["ship_median"]), people: row["ship_people"].to_i, unit: :seconds)
    ]
  end

  def number(value) = value.nil? ? nil : value.to_f.round

  # A median of whole days can fall between two (1.5): keep the half rather than round it up to 2.
  def days(value) = value.nil? ? nil : value.to_f.round(1)

  def cohort_dates = (@week ? { first_day: @week.starts_on, last_day: @week.ends_on } : {}).merge(window)

  # Players of the cohort who did not come down the visitor river: they joined another way.
  def other_route
    cohort = @week ? "AND users.signed_up_on BETWEEN :first_day AND :last_day" : ""
    sql = "SELECT COUNT(*) AS total FROM users WHERE #{MEASURED} AND users.id NOT IN (SELECT uid FROM (#{people_sql}) people WHERE uid IS NOT NULL AND #{cascade(VISITOR_STEPS.size - 1)}) #{cohort}"
    select(sql, **cohort_dates).first["total"].to_i
  end

  def select(sql, **binds)
    sql = ActiveRecord::Base.sanitize_sql_array([ sql, binds.merge(days_before: @days_before, minimum: @minimum) ])
    sql = sql.gsub(MEASURED, Analytics::Exclusion.included_sql).gsub(VISITOR_MEASURED, Analytics::Exclusion.included_sql("u"))
    ActiveRecord::Base.connection.select_all(sql, "OnboardingFunnel").to_a
  end
end
