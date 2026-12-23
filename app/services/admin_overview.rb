# The numbers on /admin besides the live waiting counts (AdminWaiting), in four sections that load on their own and are cached on their own
# (AdminCache): `hours` (every counted hour by stage: approved, pending, unshipped), `people` (who is coding, signing up and coming back), `pipeline` (the one onboarding funnel and who is stuck on each step) and
# `program` (ship reviews, approved hours and the pace to the end date, the shop, the survey).
#
# ONE set of definitions, so the page never disagrees with itself:
#   * days are Eastern dates (AdminClock), midnight to midnight, "today" still filling in;
#   * ACTIVE is the AdminMetrics headline: 15 minutes of Hackatime time on a project linked to a live Battletown project that day;
#   * CODED (the funnel's "First coded day", the day-one figure, who is stuck) is the streak rule: 15 minutes on linked projects, from the sign-up
#     day (AdminMetrics explains why the two differ);
#   * the funnel is OnboardingFunnel only.
# Counts, names for the "stuck" list (staff only, linked to the person's admin page) and nothing else about a person. Staff, simulated players
# and the testers in ANALYTICS_EXCLUDE_HCA_UIDS are left out everywhere (User.analytics_included).
module AdminOverview
  DAYS = 14
  STUCK_SHOWN = 5

  People = Data.define(:today, :days, :signups, :total_users, :onboarded, :day_one, :retention, :splits, :returning, :active_by_now, :by_now_label)
  # day: the sign-up date (their own local date); signed_up and coded are people.
  DayOne = Data.define(:date, :signed_up, :coded)
  Splits = Data.define(:verification, :referrals, :prizes, :kinds)

  HoursByStage = Data.define(:today, :stages)

  Pipeline = Data.define(:today, :funnel, :stuck)
  Stuck = Data.define(:key, :label, :total, :people)
  Person = Data.define(:id, :name, :signed_up_on)

  Program = Data.define(:today, :ships, :decision, :approved_hours, :pace, :shop, :nps, :boss)
  # The live boss (nil when none is live) and what is missing from the pools (each gap has a fallback, so these are nudges, not errors).
  Boss = Data.define(:name, :hp, :hp_left, :images, :names)
  ShipDay = Data.define(:date, :submitted, :approved, :approved_seconds)
  # median_seconds: the middle wait from sent in to decided over the last DAYS days (nil when none were decided); approved and rejected are those ships.
  Decision = Data.define(:median_seconds, :approved, :rejected)
  # total_seconds: all approved time; per_day_seconds: the average of the 7 complete days before today; days_left: to the program end (nil when unset).
  Pace = Data.define(:total_seconds, :per_day_seconds, :days_left, :ends_on, :projected_seconds)
  Shop = Data.define(:orders, :coins, :buyers)
  Nps = Data.define(:promoters, :passives, :detractors, :score, :recent_score)

  module_function

  def people(today: AdminClock.today, now: Time.current)
    stats = AdminStats.call(today: today)
    Features.preload(:returning)
    metrics = AdminMetrics.new(today: today, minimum_seconds: quick_seconds)
    days = metrics.daily(DAYS)
    People.new(
      today: today,
      days: days,
      signups: stats.signups_per_day, total_users: stats.total_users, onboarded: stats.onboarded,
      day_one: day_one(today), retention: metrics.retention,
      splits: Splits.new(verification: stats.verification, referrals: stats.referral_sources, prizes: stats.prizes, kinds: stats.project_kinds),
      returning: (ReturningMetrics.call(today: today) if Features.enabled?(:returning)),
      active_by_now: metrics.active_by_now(days.map(&:date), now: now).values, by_now_label: AdminClock.time(now)
    )
  end

  # Counted hours by stage (Hours::Stages). Not a figure per day, so `today` only names the cache entry.
  def hours(today: AdminClock.today) = HoursByStage.new(today: today, stages: ::Hours::Stages.call)

  def pipeline(today: AdminClock.today, week: nil)
    cohort = OnboardingFunnel.week_for(week, today: today)
    Pipeline.new(today: today, funnel: OnboardingFunnel.call(week: cohort, today: today), stuck: stuck(today))
  end

  def program(today: AdminClock.today)
    first = today - (DAYS - 1)
    days = ship_days(first, today)
    Program.new(today: today, ships: days, decision: decision(first, today), approved_hours: days.sum(&:approved_seconds) / 3600.0,
                pace: pace(today), shop: shop, nps: nps, boss: boss)
  end

  def quick_seconds = Game::Config.current.quick_seconds

  # ---- people ----

  # Of the people who signed up on each of the last DAYS dates (their own date), how many coded the streak minimum that same day.
  def day_one(today)
    first = today - (DAYS - 1)
    coded = "EXISTS (SELECT 1 FROM hour_entries WHERE hour_entries.user_id = users.id AND hour_entries.local_date = users.signed_up_on AND #{HourEntry.counted_toward_play_sql} HAVING SUM(hour_entries.seconds) >= #{quick_seconds.to_i})"
    rows = User.analytics_included.where(signed_up_on: first..today).group(:signed_up_on)
               .pluck(:signed_up_on, Arel.sql("COUNT(*)"), Arel.sql("COUNT(*) FILTER (WHERE #{coded})")).to_h { |date, signed, done| [ date, [ signed, done ] ] }
    (first..today).map { |date| DayOne.new(date: date, signed_up: rows.fetch(date, [ 0, 0 ]).first, coded: rows.fetch(date, [ 0, 0 ]).last) }
  end

  # ---- pipeline ----

  # A day with the streak minimum of time on linked projects, from the sign-up day (the funnel's "First coded day").
  def coded_day_sql
    days_before = Hours::Config.current.days_before_signup_counted.to_i
    "SELECT 1 FROM hour_entries WHERE hour_entries.user_id = users.id AND hour_entries.local_date >= users.signed_up_on - #{days_before} " \
      "AND #{HourEntry.counted_toward_play_sql} GROUP BY hour_entries.local_date HAVING SUM(hour_entries.seconds) >= #{quick_seconds.to_i}"
  end

  # People who stopped at each step, newest first (the nearest to coming back). Someone who signed up today or yesterday is not stuck yet.
  def stuck(today)
    stuck_conditions(today).map do |key, label, condition|
      rows = User.analytics_included.where(Arel.sql(condition)).order(id: :desc).limit(STUCK_SHOWN)
                 .pluck(:id, :display_name, :signed_up_on, Arel.sql("COUNT(*) OVER()"))
      Stuck.new(key: key, label: label, total: rows.first&.last.to_i, people: rows.map { |id, name, on, _| Person.new(id: id, name: name.presence || "No name", signed_up_on: on) })
    end
  end

  # The one definition of "stuck at a step": [key, label, SQL condition on users]. The people list (/admin/users?stuck_at=key) filters with the
  # same conditions, so its count is the figure on the dashboard.
  def stuck_conditions(today = AdminClock.today)
    hackatime = "(EXISTS (SELECT 1 FROM hackatime_connections WHERE hackatime_connections.user_id = users.id) " \
                "OR EXISTS (SELECT 1 FROM hour_entries WHERE hour_entries.user_id = users.id AND hour_entries.source = 'hackatime'))"
    shipped = "EXISTS (SELECT 1 FROM ships WHERE ships.user_id = users.id AND ships.submitted_at IS NOT NULL)"
    bought = "EXISTS (SELECT 1 FROM orders WHERE orders.user_id = users.id AND orders.kind = 'purchase' AND orders.status <> 'cancelled')"
    approved = "EXISTS (SELECT 1 FROM ships WHERE ships.user_id = users.id AND ships.status = 'approved')"
    settled = "users.signed_up_on < '#{today.iso8601}'"
    [
      [ :onboarding, "Signed up, not onboarded", "users.onboarded_at IS NULL AND #{settled}" ],
      [ :hackatime, "Onboarded, no Hackatime", "users.onboarded_at IS NOT NULL AND NOT #{hackatime} AND #{settled}" ],
      [ :coding, "Connected, never coded a day", "#{hackatime} AND NOT EXISTS (#{coded_day_sql}) AND #{settled}" ],
      [ :shipping, "Coded, never shipped", "EXISTS (#{coded_day_sql}) AND NOT #{shipped}" ],
      [ :buying, "Ship approved, never bought", "#{approved} AND NOT #{bought}" ]
    ]
  end

  # ---- program ----

  # Ships sent in and approved on each of the last DAYS Eastern dates, and the time approved that day.
  def ship_days(first, today)
    window = AdminClock.midnight(first)...AdminClock.midnight(today + 1)
    ships = Ship.where(user_id: User.analytics_included.select(:id))
    sent = ships.where(submitted_at: window).group(Arel.sql(AdminClock.sql_date("ships.submitted_at"))).count.transform_keys(&:to_date)
    approved = ships.where(status: "approved", reviewed_at: window).group(Arel.sql(AdminClock.sql_date("ships.reviewed_at")))
                    .pluck(Arel.sql(AdminClock.sql_date("ships.reviewed_at")), Arel.sql("COUNT(*)"), Arel.sql("SUM(ships.approved_seconds)"))
                    .to_h { |date, count, seconds| [ date.to_date, [ count, seconds.to_i ] ] }
    (first..today).map { |date| ShipDay.new(date: date, submitted: sent.fetch(date, 0), approved: approved.fetch(date, [ 0, 0 ]).first, approved_seconds: approved.fetch(date, [ 0, 0 ]).last) }
  end

  def decision(first, today)
    decided = Ship.where(user_id: User.analytics_included.select(:id), status: %w[approved rejected changes_needed], reviewed_at: AdminClock.midnight(first)...AdminClock.midnight(today + 1))
    median, approved, rejected = decided.pick(
      Arel.sql("percentile_cont(0.5) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM (ships.reviewed_at - ships.submitted_at)))"),
      Arel.sql("COUNT(*) FILTER (WHERE ships.status = 'approved')"), Arel.sql("COUNT(*) FILTER (WHERE ships.status IN ('rejected', 'changes_needed'))")
    )
    Decision.new(median_seconds: median&.to_f&.round, approved: approved.to_i, rejected: rejected.to_i)
  end

  # How the approved time is going: everything so far, the average of the last 7 complete days, and where that lands by the program's end date.
  def pace(today)
    ships = Ship.where(user_id: User.analytics_included.select(:id), status: "approved")
    total = ships.sum(:approved_seconds)
    week = ships.where(reviewed_at: AdminClock.midnight(today - 7)...AdminClock.midnight(today)).sum(:approved_seconds)
    ends_on = Onboarding::DailyTime.ends_on
    left = ends_on && [ (ends_on - today).to_i + 1, 0 ].max
    per_day = week / 7
    Pace.new(total_seconds: total, per_day_seconds: per_day, days_left: left, ends_on: ends_on, projected_seconds: left && total + per_day * left)
  end

  def shop
    orders = Order.where(kind: "purchase", user_id: User.analytics_included.select(:id)).where.not(status: %w[cancelled refunded])
    orders_count, coins, buyers = orders.pick(Arel.sql("COUNT(*)"), Arel.sql("COALESCE(SUM(orders.coins), 0)"), Arel.sql("COUNT(DISTINCT orders.user_id)"))
    Shop.new(orders: orders_count.to_i, coins: coins.to_i, buyers: buyers.to_i)
  end

  # The survey as it is now: one score per person (their newest answer in the last 30 days), split into the usual three groups, plus the
  # score over every answer in the last 10 days. nil while the survey is off.
  def nps
    return unless Features.enabled?(:nps)

    tally = ::Nps::Stats.tally(::Nps::Stats.latest_per_person)
    Nps.new(promoters: tally.promoters, passives: tally.passives, detractors: tally.detractors, score: tally.nps,
            recent_score: ::Nps::Stats.recent.nps)
  end

  def boss
    live = Bosses::Current.live
    left = live && Bosses::BossMath.to_hp(Bosses::BossMath.remaining(Bosses::Damage.for(live), live.hp_seconds))
    Boss.new(name: live&.name, hp: live&.hp, hp_left: left, images: BossImage.eligible.count, names: BossName.count)
  end
end
