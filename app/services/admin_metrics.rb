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
# DATES: the staff numbers' days are Eastern Time (AdminClock, `admin.dau_time_zone`): "today" is the Eastern date, and the last DAYS dates
# and the WEEKS event weeks (Friday to Thursday, Game::Weeks) are counted back from it. A person counts on a date by the date their activity is
# STORED under, and both sources store the PERSON'S OWN calendar date with no time of day:
#   - hour_entries.local_date: Hackatime is asked once per person per local day (Hackatime::HttpSource, the frozen UTC window of that local day in
#     hackatime_day_windows) and only the day's total per project is kept, never when in the day the coding happened;
#   - analytics_site_days.day: the date in the person's time zone when they used the site (AnalyticsSiteDay.touch), with no time kept.
# So for someone in Eastern Time a day here IS midnight to midnight Eastern. For anyone else it is their own midnight to midnight, counted on the
# Eastern date with the same label: that time cannot be re-cut at Eastern midnight (the instants were never stored), and moving the label by
# a guess (the half of the day that falls on another Eastern date) would merge or drop days around daylight saving changes. Keeping one
# date per person for both sources also keeps a person who visits and codes on the same day counted once. A person's date ahead of the Eastern
# today (people east of New York after their midnight) is not shown until the Eastern date gets there, so today is still filling in.
#
# The funnel and the "last active day" table stay on the streak's 15-minute rule (net ledger seconds on counted dates, EVERY project and source, so
# unlike the headline they include unlinked Hackatime projects and manual credits): they describe how far people got, not who is using the product,
# and their pages say so. The per-day "hours coded" figure is every net ledger second on counted dates,
# including Hackatime projects that are not linked to Battletown (the game credits them), and is labelled that way.
#
# Each breakdown is grouped in SQL (GROUP BY / COUNT DISTINCT / generate_series), so the query count never grows with the number of users.
# The time series are bounded by their date range; the funnel and the dropout view are all-time by definition. `call` reads each source once:
# one PERSON_DAYS pass for the daily and the weekly people, one pass over the counted ledger for the hours per day and the last active day, and
# the funnel: three queries. /admin reads the pieces it shows through AdminOverview, which AdminCache keeps for a few minutes.
class AdminMetrics
  DAYS = 28
  WEEKS = 8
  DROPOUT_DAYS = 14

  # active_users is the HEADLINE (15 minutes of linked Hackatime time); visited and active_either are the secondary figures (see the top of the file).
  Day = Data.define(:date, :active_users, :visited, :active_either, :seconds)
  Week = Data.define(:starts_on, :ends_on, :active_users, :visited, :active_either, :partial)
  Retention = Data.define(:starts_on, :active, :retained, :previous, :percent, :partial)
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

  # Every measured user's ledger rows on counted dates, linked Hackatime projects only (the same rule as Hours::Totals.counted), read in place of hour_entries.
  COUNTED_ENTRIES = <<~SQL.squish.freeze
    (SELECT hour_entries.user_id, hour_entries.local_date, hour_entries.seconds
     FROM hour_entries
     JOIN users ON users.id = hour_entries.user_id
     WHERE hour_entries.local_date >= users.signed_up_on - CAST(:days_before AS integer) AND #{HourEntry.counted_toward_play_sql} AND #{MEASURED}) AS counted_entries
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

  def self.call(today: AdminClock.today, minimum_seconds: Game::Config.current.quick_seconds, min_coded_seconds: Config.current.dau_min_coded_seconds,
                either_min_coded_seconds: Config.current.dau_either_min_coded_seconds)
    new(today: today, minimum_seconds: minimum_seconds, min_coded_seconds: min_coded_seconds, either_min_coded_seconds: either_min_coded_seconds).call
  end

  # Just the active people of the last `days` dates (one query, nothing else): for the /admin landing page, which must not run the funnel
  # and dropout queries that `call` does. Each Day has `seconds` nil: the hours are not read.
  def self.daily_active(days:, today: AdminClock.today, min_coded_seconds: Config.current.dau_min_coded_seconds,
                        either_min_coded_seconds: Config.current.dau_either_min_coded_seconds)
    new(today: today, minimum_seconds: Game::Config.current.quick_seconds, min_coded_seconds: min_coded_seconds,
        either_min_coded_seconds: either_min_coded_seconds).daily_active(days)
  end

  # `minimum_seconds` is the 15-minute streak rule of the funnel and the last-active table (linked projects); `min_coded_seconds` is the headline's
  # linked Hackatime time (also 15 minutes today, but its own setting); `either_min_coded_seconds` is the coding side of the secondary "either way".
  def initialize(today:, minimum_seconds:, min_coded_seconds: Config.current.dau_min_coded_seconds, either_min_coded_seconds: Config.current.dau_either_min_coded_seconds)
    @today = today
    @minimum = Integer(minimum_seconds)
    @min_coded = Integer(min_coded_seconds)
    @either_min = Integer(either_min_coded_seconds)
    @days_before = Hours::Config.current.days_before_signup_counted
  end

  def call
    first = @today - (DAYS - 1)
    weeks = Game::Weeks.recent(WEEKS, today: @today)
    by_day, by_week = people(first, weeks.first.starts_on)
    seconds, last_active = hours(first, dropout: true)
    Metrics.new(today: @today, minimum_seconds: @minimum, min_coded_seconds: @min_coded, either_min_coded_seconds: @either_min,
                daily: day_rows(first, by_day, seconds), weekly: week_rows(weeks, by_week), funnel: funnel, dropout: dropout_rows(last_active))
  end

  # The last `days` (DAYS by default) dates, oldest first, zero-filled: active people (the headline, and the two secondary figures above) and the sum of each user's net
  # ledger seconds that day, linked projects only (a user-day below zero, from a correction, counts as zero, like Hours::Totals).
  def daily(days = DAYS)
    first = @today - (days - 1)
    day_rows(first, people(first).first, hours(first).first)
  end

  # The same days with the active people only (one query; `seconds` is nil).
  def daily_active(days = DAYS)
    first = @today - (days - 1)
    day_rows(first, people(first).first, nil)
  end

  # The last WEEKS event weeks (Friday to Thursday, Game::Weeks, of the dates above: the current week is the one holding the Eastern today), oldest
  # first (the newest is the current, partial week): distinct people on at least one date in the week, for each of the three figures.
  def weekly
    weeks = Game::Weeks.recent(WEEKS, today: @today)
    week_rows(weeks, people(nil, weeks.first.starts_on).last)
  end

  # For each of `dates`, how many people were active that date (the headline definition, above) as the ledger stood at the same time of day as `now`
  # on that date in the admin zone: { Date => count }, zero-filled. Only rows the sync had written by then (hour_entries.recorded_at <= that date's
  # cutoff), only people already onboarded and only links already made. It answers "how many by this time?" for every day, so today's so-far bar can be
  # held against the same point of each earlier day. One query: the cutoffs are a VALUES list joined to the ledger. The cutoff is built as a local time
  # (AdminClock.zone.local), so a daylight saving day keeps the wall-clock time. Today's cutoff is `now` itself. A limit: it reads today's tables, so a
  # link removed, a project archived or a person deleted since then cannot be brought back; it is close to what the page showed then, not exactly it.
  def active_by_now(dates, now: Time.current)
    clock = now.in_time_zone(AdminClock.zone)
    connection = ActiveRecord::Base.connection
    cutoffs = dates.to_h { |date| [ date, date == clock.to_date ? now : AdminClock.zone.local(date.year, date.month, date.day, clock.hour, clock.min, clock.sec) ] }
    values = cutoffs.map { |date, cutoff| "(CAST(#{connection.quote(date.iso8601)} AS date), CAST(#{connection.quote(cutoff.utc.strftime('%Y-%m-%d %H:%M:%S'))} AS timestamp))" }.join(", ")
    rows = select(<<~SQL)
      SELECT active_people.day AS day, COUNT(*) AS people FROM (
        SELECT cutoffs.day AS day, hour_entries.user_id AS user_id
        FROM (VALUES #{values}) AS cutoffs(day, cutoff)
        JOIN hour_entries ON hour_entries.local_date = cutoffs.day
        JOIN users ON users.id = hour_entries.user_id
        WHERE hour_entries.source = 'hackatime'
          AND hour_entries.recorded_at <= cutoffs.cutoff
          AND hour_entries.local_date >= users.signed_up_on - CAST(:days_before AS integer)
          AND users.onboarded_at IS NOT NULL AND users.onboarded_at <= cutoffs.cutoff
          AND EXISTS (SELECT 1 FROM hackatime_links
                      JOIN projects ON projects.id = hackatime_links.project_id AND projects.status = 'active'
                      WHERE hackatime_links.user_id = hour_entries.user_id AND hackatime_links.hackatime_project = hour_entries.hackatime_project
                        AND hackatime_links.created_at <= cutoffs.cutoff)
          AND #{MEASURED}
        GROUP BY cutoffs.day, hour_entries.user_id
        HAVING SUM(hour_entries.seconds) >= :min_coded
      ) AS active_people
      GROUP BY active_people.day
    SQL
    counts = rows.to_h { |row| [ row["day"].to_date, row["people"].to_i ] }
    dates.to_h { |date| [ date, counts.fetch(date, 0) ] }
  end

  # Weekly retention, over the event weeks of `weeks` (WEEKS by default, oldest first): how many people were active that week (the headline's
  # definition: 15 minutes of linked Hackatime time on a day of the week) and how many of them were also active the week before. The first week
  # has no week before in view, so its `percent` is nil; a week still going (`partial`) is returned too, but its percent is not final.
  # One query over PERSON_DAYS.
  def retention(weeks = WEEKS)
    list = Game::Weeks.recent(weeks, today: @today)
    first = list.first.starts_on
    rows = select(<<~SQL, first: first, last: @today, first_week: first).to_h { |row| [ row["starts_on"].to_date, row ] }
      WITH person_days AS (SELECT * FROM #{PERSON_DAYS}),
      active_weeks AS (
        SELECT DISTINCT person_days.user_id, CAST(:first_week AS date) + 7 * ((person_days.day - CAST(:first_week AS date)) / 7) AS starts_on
        FROM person_days WHERE person_days.day >= :first_week AND person_days.linked_seconds >= :min_coded
      )
      SELECT this_week.starts_on, COUNT(*) AS active, COUNT(last_week.user_id) AS retained
      FROM active_weeks this_week
      LEFT JOIN active_weeks last_week ON last_week.user_id = this_week.user_id AND last_week.starts_on = this_week.starts_on - 7
      GROUP BY this_week.starts_on
    SQL
    list.each_with_index.map do |week, index|
      active = rows.dig(week.starts_on, "active").to_i
      retained = rows.dig(week.starts_on, "retained").to_i
      before = index.zero? ? nil : rows.dig(list[index - 1].starts_on, "active").to_i
      Retention.new(starts_on: week.starts_on, active: active, retained: retained, previous: before,
                    percent: before.to_i.positive? ? (retained * 100.0 / before).round(1) : nil, partial: week.ends_on > @today)
    end
  end

  # How many users ever reached each step (each step on its own, all-time), and the share of everyone who signed up.
  # Correlated EXISTS on the per-user indexes, not `IN (subquery)`: PostgreSQL does not hash an IN list inside an
  # aggregate FILTER, so with a large ledger it re-read the whole subquery once per user (tens of seconds). Each probe stops at the first match,
  # which measured about three times faster than joining per-step id lists built from the whole ledger.
  def funnel
    row = select(<<~SQL, minimum: @minimum).first
      SELECT COUNT(*) AS signed_up,
             COUNT(*) FILTER (WHERE users.onboarded_at IS NOT NULL) AS onboarded,
             COUNT(*) FILTER (WHERE EXISTS (SELECT 1 FROM hackatime_connections WHERE hackatime_connections.user_id = users.id)
                                 OR EXISTS (SELECT 1 FROM hour_entries WHERE hour_entries.user_id = users.id AND hour_entries.source = 'hackatime')) AS hackatime,
             COUNT(*) FILTER (WHERE EXISTS (
               SELECT 1 FROM hour_entries
               WHERE hour_entries.user_id = users.id AND hour_entries.local_date >= users.signed_up_on - CAST(:days_before AS integer)
                 AND #{HourEntry.counted_toward_play_sql}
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
  def dropout = dropout_rows(hours(nil, dropout: true).last)

  private

  # The three people counts per date from `first_day` and per event week from `first_week` (either nil to leave that half out), from ONE PERSON_DAYS pass:
  # [{ Date => counts }, { week start => counts }], each counts being { active_users:, visited:, active_either: }. A date counts once per person; a
  # week counts each person once (COUNT DISTINCT). A date's week is found by arithmetic from `first_week` (the weeks are consecutive Fridays), not by
  # joining every week to every person-day.
  def people(first_day, first_week = nil)
    branches = []
    if first_day
      branches << <<~SQL
        SELECT 'day' AS kind, person_days.day AS starts_on, #{self.class.people_counts('COUNT(*)')}
        FROM person_days WHERE person_days.day >= :first_day GROUP BY person_days.day
      SQL
    end
    if first_week
      branches << <<~SQL
        SELECT 'week' AS kind, CAST(:first_week AS date) + 7 * ((person_days.day - CAST(:first_week AS date)) / 7) AS starts_on,
               #{self.class.people_counts('COUNT(DISTINCT person_days.user_id)')}
        FROM person_days WHERE person_days.day >= :first_week GROUP BY 2
      SQL
    end
    rows = select(<<~SQL, first: [ first_day, first_week ].compact.min, last: @today, first_day: first_day, first_week: first_week)
      WITH person_days AS (SELECT * FROM #{PERSON_DAYS})
      #{branches.join(' UNION ALL ')}
    SQL
    by_kind = rows.group_by { |row| row["kind"] }
    %w[day week].map do |kind|
      Array(by_kind[kind]).to_h { |row| [ row["starts_on"].to_date, { active_users: row["active_users"].to_i, visited: row["visited"].to_i, active_either: row["active_either"].to_i } ] }
    end
  end

  # Every measured person's net ledger seconds per counted date up to today, read ONCE for: the hours coded on each date from `first_day` (nil leaves
  # them out; a person-day below zero counts as zero) and, with `dropout`, how many days ago each person's last active date (at least `@minimum`
  # seconds, the streak rule) was. Returns [{ Date => seconds }, { days ago (capped) => people }].
  def hours(first_day, dropout: false)
    branches = []
    if first_day
      branches << <<~SQL
        SELECT 'day' AS kind, day::date AS day, NULL::integer AS days_ago, COALESCE(SUM(GREATEST(per_day.seconds, 0)), 0) AS value
        FROM generate_series(CAST(:first AS date), CAST(:last AS date), interval '1 day') AS day
        LEFT JOIN per_day ON per_day.local_date = day::date
        GROUP BY day
      SQL
    end
    if dropout
      branches << <<~SQL
        SELECT 'dropout' AS kind, NULL::date AS day, LEAST(CAST(:last AS date) - last_active.last_day, :cap) AS days_ago, COUNT(*) AS value
        FROM (SELECT user_id, MAX(local_date) AS last_day FROM per_day WHERE seconds >= :minimum GROUP BY user_id) AS last_active
        GROUP BY 3
      SQL
    end
    # Only the dates shown when nobody's last active date is needed.
    since = dropout ? "" : "AND local_date >= :first"
    rows = select(<<~SQL, first: first_day, last: @today, minimum: @minimum, cap: DROPOUT_DAYS + 1)
      WITH per_day AS (
        SELECT user_id, local_date, SUM(seconds) AS seconds
        FROM #{COUNTED_ENTRIES}
        WHERE local_date <= :last #{since}
        GROUP BY user_id, local_date
      )
      #{branches.join(' UNION ALL ')}
    SQL
    by_kind = rows.group_by { |row| row["kind"] }
    [ Array(by_kind["day"]).to_h { |row| [ row["day"].to_date, row["value"].to_i ] },
      Array(by_kind["dropout"]).to_h { |row| [ row["days_ago"].to_i, row["value"].to_i ] } ]
  end

  # Oldest first, zero-filled. `seconds` nil leaves the hours out (Day#seconds nil).
  def day_rows(first, by_day, seconds)
    (first..@today).map { |date| Day.new(date: date, **by_day.fetch(date, NONE), seconds: seconds&.fetch(date, 0)) }
  end

  def week_rows(weeks, by_week)
    weeks.map do |week|
      starts_on = week.starts_on
      Week.new(starts_on: starts_on, ends_on: starts_on + 6, **by_week.fetch(starts_on, NONE), partial: starts_on + 6 > @today)
    end
  end

  # Today, 1..DROPOUT_DAYS, then "more than" (everyone who has ever had an active day is in exactly one bucket).
  def dropout_rows(counts)
    (0..DROPOUT_DAYS + 1).map { |days| Bucket.new(label: bucket_label(days), count: counts.fetch(days, 0)) }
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
