# Aggregate engagement metrics for /admin and /admin/metrics: counts and sums only, never a name, email, Slack id or uid.
#
# DAILY ACTIVE PEOPLE (the headline number on /admin, in the daily and weekly tables, and the hourly snapshot's people.active) is ONE definition.
# A person is active on a date when their net HACKATIME-sourced ledger seconds that date, on Hackatime projects LINKED to one of their live (not archived)
# Battletown projects, reach `admin.dau_min_coded_seconds` (config/game.yml: 15 minutes). Visits do NOT make anyone active in the headline.
# Time on a Hackatime project that is not linked to a Battletown project is in the ledger (Hours::Sync credits every project Hackatime reports)
# but is NOT activity here; nor are manual credits, staff adjustments or simulated hours (source other than "hackatime").
# The rule keeps the game's sign-up cutoff (Hours::Days.first_counted_date: hours dated before the local date a person signed up on, minus
# `hours.days_before_signup_counted`, count for nothing), so Hackatime back-fill from before they joined does not make them active on those days,
# and is left out for people who have not finished onboarding. Staff, simulated players and the testers in ANALYTICS_EXCLUDE_HCA_UIDS are left out
# of every number (Analytics::Exclusion.included_sql). Each person counts once per day.
#
# Two SECONDARY figures are kept beside it (the owner asked that no history of the older definition be lost; they never replace the headline):
#   visited        "used the platform": a row in analytics_site_days (one per person per day, written by Analytics::Controller from a signed-in
#                  HTML page view: not an asset, JSON, poll, cable or Turbo Frame request, not the staff, dev or API areas), for people who have
#                  finished onboarding (from the day before they did). Visit data starts on Nov 26 and misses people who send Do Not Track or
#                  Global Privacy Control and any time analytics is paused.
#   active_either  the older definition (PR #106): visited OR coded at least `admin.dau_either_min_coded_seconds` (one minute) on a linked live project.
#
# DATES: both sources are keyed by the PERSON'S LOCAL date (the ledger freezes it per row, analytics_site_days stores it from their time zone),
# so a "day" here is each person's own calendar day, labelled as a date. Neither source keeps the instant, so a UTC date cannot be rebuilt
# exactly; using the local date for both keeps a person who visits and codes on the same local day counted once. "Today" is the UTC date (like
# AdminStats), so the newest day is still filling in, and a local date ahead of UTC today is not counted until UTC reaches it.
#
# The funnel and the "last active day" table stay on the streak's 15-minute rule (net ledger seconds on counted dates, EVERY project and source, so
# unlike the headline they include unlinked Hackatime projects and manual credits): they describe how far people got, not who is using the product,
# and their pages say so. The per-day "hours coded" figure is every net ledger second on counted dates,
# including Hackatime projects that are not linked to Battletown (the game credits them), and is labelled that way.
#
# Each breakdown is one grouped query (GROUP BY / COUNT DISTINCT / generate_series), so the query count never grows with the number of users.
# The time series are bounded by their date range; the funnel and the dropout view are all-time by definition.
class AdminMetrics
  DAYS = 28
  WEEKS = 8
  DROPOUT_DAYS = 14

  # active_users is the HEADLINE (15 minutes of linked Hackatime time); visited and active_either are the secondary figures (see the top of the file).
  Day = Data.define(:date, :active_users, :visited, :active_either, :seconds)
  Week = Data.define(:starts_on, :ends_on, :active_users, :visited, :active_either, :partial)
  Step = Data.define(:label, :count, :percent)
  Bucket = Data.define(:label, :count)
  Metrics = Data.define(:today, :minimum_seconds, :min_coded_seconds, :either_min_coded_seconds, :daily, :weekly, :funnel, :dropout)

  # A day or week nobody was active on.
  NONE = { active_users: 0, visited: 0, active_either: 0 }.freeze

  FUNNEL_STEPS = {
    signed_up: "Signed up",
    onboarded: "Onboarded",
    hackatime: "Connected Hackatime",
    coded: "First coded day",
    shipped: "First ship submitted",
    approved: "First ship approved",
    purchased: "First purchase"
  }.freeze

  # Where Analytics::Exclusion.included_sql goes in a query (put in after the binds, so a uid is never read as a bind name).
  MEASURED = "/*measured*/".freeze

  # Every measured user's ledger rows on counted dates (the same rule as Hours::Totals.counted), read in place of hour_entries.
  COUNTED_ENTRIES = <<~SQL.squish.freeze
    (SELECT hour_entries.user_id, hour_entries.local_date, hour_entries.seconds
     FROM hour_entries
     JOIN users ON users.id = hour_entries.user_id
     WHERE hour_entries.local_date >= users.signed_up_on - CAST(:days_before AS integer) AND #{MEASURED}) AS counted_entries
  SQL

  # One row per (person, date) that could be active between :first and :last, with whether they used the platform that date and their net Hackatime
  # seconds on linked live projects. Rows with coding below the lower of the two coding minimums are left out, so the table stays small. Needs the
  # binds :first, :last, :min_coded, :either_min and :days_before, and the MEASURED placeholder. The three people counts are FILTERs over it.
  PERSON_DAYS = <<~SQL.squish.freeze
    (SELECT facts.user_id AS user_id, facts.day AS day, BOOL_OR(facts.visited) AS visited, COALESCE(SUM(facts.linked_seconds), 0) AS linked_seconds
     FROM (
       SELECT site_days.user_id AS user_id, site_days.day AS day, TRUE AS visited, 0 AS linked_seconds
       FROM analytics_site_days AS site_days
       JOIN users ON users.id = site_days.user_id
       WHERE site_days.day BETWEEN :first AND :last
         AND users.onboarded_at IS NOT NULL AND site_days.day >= CAST(users.onboarded_at AS date) - 1
         AND #{MEASURED}
       UNION ALL
       SELECT hour_entries.user_id AS user_id, hour_entries.local_date AS day, FALSE AS visited, SUM(hour_entries.seconds) AS linked_seconds
       FROM hour_entries
       JOIN users ON users.id = hour_entries.user_id
       WHERE hour_entries.source = 'hackatime'
         AND hour_entries.local_date BETWEEN :first AND :last
         AND hour_entries.local_date >= users.signed_up_on - CAST(:days_before AS integer)
         AND users.onboarded_at IS NOT NULL
         AND EXISTS (SELECT 1 FROM hackatime_links
                     JOIN projects ON projects.id = hackatime_links.project_id AND projects.status = 'active'
                     WHERE hackatime_links.user_id = hour_entries.user_id AND hackatime_links.hackatime_project = hour_entries.hackatime_project)
         AND #{MEASURED}
       GROUP BY hour_entries.user_id, hour_entries.local_date
       HAVING SUM(hour_entries.seconds) >= LEAST(:min_coded, :either_min)
     ) AS facts
     GROUP BY facts.user_id, facts.day) AS person_days
  SQL

  # The three counts over PERSON_DAYS (headline, used the platform, either way) as FILTERed aggregates. `count` is COUNT(*) per day (one row a person)
  # or COUNT(DISTINCT person_days.user_id) over a week.
  def self.people_counts(count)
    <<~SQL.squish
      #{count} FILTER (WHERE person_days.linked_seconds >= :min_coded) AS active_users,
      #{count} FILTER (WHERE person_days.visited) AS visited,
      #{count} FILTER (WHERE person_days.visited OR person_days.linked_seconds >= :either_min) AS active_either
    SQL
  end

  def self.call(today: Time.current.utc.to_date, minimum_seconds: Game::Config.current.quick_seconds, min_coded_seconds: Config.current.dau_min_coded_seconds,
                either_min_coded_seconds: Config.current.dau_either_min_coded_seconds)
    new(today: today, minimum_seconds: minimum_seconds, min_coded_seconds: min_coded_seconds, either_min_coded_seconds: either_min_coded_seconds).call
  end

  # Just the active people of the last `days` dates (one query, nothing else): for the /admin landing page, which must not run the funnel
  # and dropout queries that `call` does. Each Day has `seconds` nil: the hours are not read.
  def self.daily_active(days:, today: Time.current.utc.to_date, min_coded_seconds: Config.current.dau_min_coded_seconds,
                        either_min_coded_seconds: Config.current.dau_either_min_coded_seconds)
    new(today: today, minimum_seconds: Game::Config.current.quick_seconds, min_coded_seconds: min_coded_seconds,
        either_min_coded_seconds: either_min_coded_seconds).daily_active(days)
  end

  # `minimum_seconds` is the 15-minute streak rule of the funnel and the last-active table (every project); `min_coded_seconds` is the headline's
  # linked Hackatime time (also 15 minutes today, but its own setting); `either_min_coded_seconds` is the coding side of the secondary "either way".
  def initialize(today:, minimum_seconds:, min_coded_seconds: Config.current.dau_min_coded_seconds, either_min_coded_seconds: Config.current.dau_either_min_coded_seconds)
    @today = today
    @minimum = Integer(minimum_seconds)
    @min_coded = Integer(min_coded_seconds)
    @either_min = Integer(either_min_coded_seconds)
    @days_before = Hours::Config.current.days_before_signup_counted
  end

  def call
    Metrics.new(today: @today, minimum_seconds: @minimum, min_coded_seconds: @min_coded, either_min_coded_seconds: @either_min, daily: daily, weekly: weekly, funnel: funnel, dropout: dropout)
  end

  # The last `days` (DAYS by default) dates, oldest first, zero-filled: active people (the headline, and the two secondary figures above) and the sum of each user's net
  # ledger seconds that day, every project (a user-day below zero, from a correction, counts as zero, like Hours::Totals).
  def daily(days = DAYS)
    first = @today - (days - 1)
    active = active_by_day(first)
    rows = select(<<~SQL, first: first, last: @today)
      SELECT day::date AS day, COALESCE(SUM(GREATEST(per_day.seconds, 0)), 0) AS seconds
      FROM generate_series(CAST(:first AS date), CAST(:last AS date), interval '1 day') AS day
      LEFT JOIN (
        SELECT user_id, local_date, SUM(seconds) AS seconds
        FROM #{COUNTED_ENTRIES}
        WHERE local_date BETWEEN :first AND :last
        GROUP BY user_id, local_date
      ) AS per_day ON per_day.local_date = day::date
      GROUP BY day
      ORDER BY day
    SQL
    rows.map do |row|
      date = row["day"].to_date
      Day.new(date: date, **active.fetch(date, NONE), seconds: row["seconds"].to_i)
    end
  end

  # The same days with the active people only (one query; `seconds` is nil).
  def daily_active(days = DAYS)
    first = @today - (days - 1)
    active = active_by_day(first)
    (first..@today).map { |date| Day.new(date: date, **active.fetch(date, NONE), seconds: nil) }
  end

  # The last WEEKS event weeks (Friday to Thursday, Game::Weeks), oldest first (the newest is the current, partial week): distinct people on at least one
  # date in the week, for each of the three figures.
  def weekly
    weeks = Game::Weeks.recent(WEEKS, today: @today)
    first_start = weeks.first.starts_on
    last_start = weeks.last.starts_on
    rows = select(<<~SQL, first: first_start, last: @today, first_week: first_start, last_week: last_start)
      SELECT week_start::date AS week_start, #{self.class.people_counts('COUNT(DISTINCT person_days.user_id)')}
      FROM generate_series(CAST(:first_week AS date), CAST(:last_week AS date), interval '7 days') AS week_start
      LEFT JOIN #{PERSON_DAYS} ON person_days.day >= week_start::date AND person_days.day < week_start::date + 7
      GROUP BY week_start
      ORDER BY week_start
    SQL
    rows.map do |row|
      starts_on = row["week_start"].to_date
      Week.new(starts_on: starts_on, ends_on: starts_on + 6, active_users: row["active_users"].to_i, visited: row["visited"].to_i,
               active_either: row["active_either"].to_i, partial: starts_on + 6 > @today)
    end
  end

  # How many users ever reached each step (each step on its own, all-time), and the share of everyone who signed up.
  # Correlated EXISTS on the per-user indexes, not `IN (subquery)`: PostgreSQL does not hash an IN list inside an
  # aggregate FILTER, so with a large ledger it re-read the whole subquery once per user (tens of seconds).
  def funnel
    row = select(<<~SQL, minimum: @minimum).first
      SELECT COUNT(*) AS signed_up,
             COUNT(*) FILTER (WHERE users.onboarded_at IS NOT NULL) AS onboarded,
             COUNT(*) FILTER (WHERE EXISTS (SELECT 1 FROM hackatime_connections WHERE hackatime_connections.user_id = users.id)
                                 OR EXISTS (SELECT 1 FROM hour_entries WHERE hour_entries.user_id = users.id AND hour_entries.source = 'hackatime')) AS hackatime,
             COUNT(*) FILTER (WHERE EXISTS (
               SELECT 1 FROM hour_entries
               WHERE hour_entries.user_id = users.id AND hour_entries.local_date >= users.signed_up_on - CAST(:days_before AS integer)
               GROUP BY hour_entries.local_date HAVING SUM(hour_entries.seconds) >= :minimum
             )) AS coded,
             COUNT(*) FILTER (WHERE EXISTS (SELECT 1 FROM ships WHERE ships.user_id = users.id AND ships.submitted_at IS NOT NULL)) AS shipped,
             COUNT(*) FILTER (WHERE EXISTS (SELECT 1 FROM ships WHERE ships.user_id = users.id AND ships.status = 'approved')) AS approved,
             COUNT(*) FILTER (WHERE EXISTS (
               SELECT 1 FROM orders WHERE orders.user_id = users.id AND orders.kind = 'purchase' AND orders.status <> 'cancelled'
             )) AS purchased
      FROM users
      WHERE #{MEASURED}
    SQL
    total = row["signed_up"].to_i
    FUNNEL_STEPS.map do |key, label|
      count = row[key.to_s].to_i
      Step.new(label: label, count: count, percent: total.zero? ? 0.0 : (count * 100.0 / total).round(1))
    end
  end

  # Users by how many days ago their last active local date was: today, 1..DROPOUT_DAYS, then "more than"
  # (everyone who has ever had an active day is in exactly one bucket). Future local dates are ignored.
  def dropout
    rows = select(<<~SQL, today: @today, minimum: @minimum, cap: DROPOUT_DAYS + 1)
      SELECT LEAST(CAST(:today AS date) - last_day, :cap) AS days_ago, COUNT(*) AS users
      FROM (
        SELECT user_id, MAX(local_date) AS last_day
        FROM (
          SELECT user_id, local_date
          FROM #{COUNTED_ENTRIES}
          WHERE local_date <= :today
          GROUP BY user_id, local_date
          HAVING SUM(seconds) >= :minimum
        ) AS active_days
        GROUP BY user_id
      ) AS last_active
      GROUP BY 1
    SQL
    counts = rows.to_h { |row| [ row["days_ago"].to_i, row["users"].to_i ] }
    (0..DROPOUT_DAYS + 1).map { |days| Bucket.new(label: bucket_label(days), count: counts.fetch(days, 0)) }
  end

  private

  # { Date => { active_users:, visited:, active_either: } } from `first` to today: one query.
  def active_by_day(first)
    rows = select(<<~SQL, first: first, last: @today)
      SELECT person_days.day AS day, #{self.class.people_counts('COUNT(*)')}
      FROM #{PERSON_DAYS}
      GROUP BY person_days.day
    SQL
    rows.to_h { |row| [ row["day"].to_date, { active_users: row["active_users"].to_i, visited: row["visited"].to_i, active_either: row["active_either"].to_i } ] }
  end

  def bucket_label(days)
    case days
    when 0 then "Today"
    when 1 then "1 day ago"
    when DROPOUT_DAYS + 1 then "More than #{DROPOUT_DAYS} days ago"
    else "#{days} days ago"
    end
  end

  def select(sql, **binds)
    sql = ActiveRecord::Base.sanitize_sql_array([ sql, binds.merge(days_before: @days_before, min_coded: @min_coded, either_min: @either_min) ])
    sql = sql.gsub(MEASURED, Analytics::Exclusion.included_sql)
    ActiveRecord::Base.connection.select_all(sql, "AdminMetrics").to_a
  end
end
