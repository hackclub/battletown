# Aggregate, PII-free numbers for the admin dashboard: only counts, never an email, name, Slack ID or uid.
# TWO queries in all: one GROUPING SETS count over the users (the total, how many onboarded, and each split: verification, referral source,
# prize pick, project kind), and one grouped count of the sign-ups of the last SIGNUP_DAYS days. Staff, simulated players and the testers in
# ANALYTICS_EXCLUDE_HCA_UIDS are not counted (User.analytics_included). Exact counts are shown: admins are staff, so small
# buckets are not masked (revisit with a "<5" rule if the dashboard is ever shared more widely).
class AdminStats
  SIGNUP_DAYS = 14

  Row = Data.define(:label, :count)
  Stats = Data.define(:total_users, :signups_per_day, :onboarded, :verification, :referral_sources,
                      :prizes, :project_kinds)

  # The splits, in the order GROUPING() numbers them: a bit is 1 for a column the row is NOT grouped by (the first column is the highest bit).
  SPLITS = { 0b0111 => :verification, 0b1011 => :referral, 0b1101 => :prize, 0b1110 => :kind, 0b1111 => :total }.freeze
  GROUPING_SETS = "GROUPING SETS ((users.verification_status), (users.referral_source), (users.prize_key), (users.project_kind), ())".freeze

  def self.call(today: AdminClock.today) = new(today: today).call

  def initialize(today:)
    @today = today
  end

  def call
    counts, total, onboarded = grouped
    Stats.new(
      total_users: total,
      signups_per_day: signups_per_day,
      onboarded: onboarded,
      verification: verification(counts[:verification]),
      referral_sources: referral_sources(counts[:referral]),
      prizes: prizes(counts[:prize]),
      project_kinds: project_kinds(counts[:kind])
    )
  end

  private

  def users = User.analytics_included

  # [{ split => { value => count } }, total users, onboarded users], from one query.
  def grouped
    rows = users.group(Arel.sql(GROUPING_SETS)).pluck(
      Arel.sql("GROUPING(users.verification_status, users.referral_source, users.prize_key, users.project_kind)"),
      Arel.sql("users.verification_status"), Arel.sql("users.referral_source"), Arel.sql("users.prize_key"), Arel.sql("users.project_kind"),
      Arel.sql("COUNT(*)"), Arel.sql("COUNT(users.onboarded_at)")
    )
    counts = Hash.new { |hash, split| hash[split] = {} }
    total = onboarded = 0
    rows.each do |mask, verification, referral, prize, kind, count, onboarded_count|
      case SPLITS[mask]
      when :total then total, onboarded = count, onboarded_count
      when :verification then counts[:verification][verification] = count
      when :referral then counts[:referral][referral] = count
      when :prize then counts[:prize][prize] = count
      when :kind then counts[:kind][kind] = count
      end
    end
    [ counts, total, onboarded ]
  end

  # Last SIGNUP_DAYS days in Eastern Time (AdminClock: the sign-up instant's Eastern date, midnight to midnight), oldest first, zero-filled.
  def signups_per_day
    first_day = @today - (SIGNUP_DAYS - 1)
    counts = users.where(created_at: AdminClock.midnight(first_day)...AdminClock.midnight(@today + 1))
                 .group(Arel.sql(AdminClock.sql_date("users.created_at"))).count
                 .transform_keys { |day| day.to_date }
    (first_day..@today).map { |day| Row.new(label: day.iso8601, count: counts.fetch(day, 0)) }
  end

  def verification(counts)
    User.verification_statuses.keys.map { |status| Row.new(label: status.humanize, count: counts.fetch(status, 0)) }
  end

  # Known keys use their display name; stored keys we do not recognise are folded into "other"; no answer is its own row.
  def referral_sources(counts)
    other = ReferralSource.other
    known = ReferralSource.all.map(&:key)
    rows = ReferralSource.all.map { |source| Row.new(label: source.name, count: counts.fetch(source.key, 0)) }
    unknown = counts.sum { |key, count| key.nil? || known.include?(key) ? 0 : count }
    rows.map! { |row| row.label == other.name ? row.with(count: row.count + unknown) : row }
    rows << Row.new(label: "No answer", count: counts.fetch(nil, 0))
    rows.reject { |row| row.count.zero? }
  end

  def prizes(counts)
    rows = Prize.paid.map { |prize| Row.new(label: prize.name, count: counts.fetch(prize.key, 0)) }
    # An archived item stays in the stats for as long as anyone still has it picked.
    archived = Prize.all.reject(&:active?).filter_map do |prize|
      Row.new(label: "#{prize.name} (archived)", count: counts.fetch(prize.key, 0)) if counts.fetch(prize.key, 0).positive?
    end
    rows.concat(archived)
    rows << Row.new(label: "No pick yet", count: counts.fetch(nil, 0))
    retired = counts.sum { |key, count| key.nil? || Prize.find(key) ? 0 : count }
    rows << Row.new(label: "Prize no longer offered", count: retired) if retired.positive?
    rows
  end

  def project_kinds(counts)
    rows = User::PROJECT_KINDS.map { |kind| Row.new(label: kind.humanize, count: counts.fetch(kind, 0)) }
    rows << Row.new(label: "Not chosen", count: counts.fetch(nil, 0))
  end
end
