# The numbers the external stats page reads, from GET /admin/stats.json (staff session only, like every /admin page). Aggregates only: counts and
# dates, never a person. It reshapes what /admin already works out (AdminWaiting, AdminMetrics) so the two never disagree.
class StatsJson
  DAYS = 28

  def initialize(today: AdminClock.today, now: Time.current)
    @today = today
    @now = now
  end

  def as_json(*)
    {
      program: "battletown", generated_at: @now.iso8601,
      queues: { review: review, flagged: flagged, fulfillment: fulfillment },
      daily_active_users: daily_active_users,
      weighted_projects: weighted_projects
    }
  end

  private

  def review
    count, oldest = Ship.waiting.pick(Arel.star.count, Ship.arel_table[:submitted_at].minimum)
    { count:, oldest_at: oldest&.iso8601 }
  end

  # Waiting ships whose project a reviewer flagged (a subset of the review queue).
  def flagged
    count, oldest = Ship.waiting.joins(:project).where(projects: { review_status: "flagged" }).pick(Arel.star.count, Ship.arel_table[:submitted_at].minimum)
    { count:, oldest_at: oldest&.iso8601 }
  end

  # Orders staff still have to act on (requested or on hold).
  def fulfillment
    count, oldest = Order.where(status: %w[requested on_hold]).pick(Arel.star.count, Order.arel_table[:created_at].minimum)
    { count:, oldest_at: oldest&.iso8601 }
  end

  # The headline daily active people of /admin (15 minutes of linked Hackatime time), on Eastern days, oldest first.
  def daily_active_users
    AdminMetrics.daily_active(days: DAYS, today: @today).map { |day| { date: day.date.iso8601, count: day.active_users } }
  end

  # Battle Town has no project weighting: a ship is approved or it is not, and review adjusts its hours. So a weighted project is one approved
  # ship of a measured player (staff and test accounts left out, as on /admin), counted on the Eastern day it was approved.
  def weighted_projects
    ships = Ship.where(status: "approved", user_id: User.analytics_included.select(:id))
    counts = ships.group(Arel.sql(AdminClock.sql_date("ships.reviewed_at"))).count
    by_day = counts.map { |date, count| { date: date.to_date.iso8601, count: } }.sort_by { it[:date] }
    { total: counts.values.sum, by_day: }
  end
end
