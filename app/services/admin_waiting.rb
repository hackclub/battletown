# What is waiting on staff right now, for the top of /admin: LIVE counts, never cached (a ship decided a second ago must not still show as waiting).
# Counts and one age only. Each is a cheap grouped read; a count of nil means the part is switched off (its flag), so the page leaves the tile out.
#
#   waiting = AdminWaiting.call
#   waiting.total        # ships + requested orders + requested merch claims: the things a person decides
#   waiting.oldest_at    # when the oldest waiting ship was sent in
class AdminWaiting
  Result = Data.define(:ships, :ships_flagged, :oldest_at, :flagged_projects, :orders_requested, :orders_held, :merch_requested,
                       :unified, :r2, :nps) do
    def total = ships + orders_requested + merch_requested.to_i

    # Something the systems need looked at (the Unified push, image deletions, the survey's Airtable sync).
    def systems = unified.to_i + r2 + nps.to_i
  end

  def self.call = new.call

  def call
    Features.preload(:merch_track, :nps, :unified_airtable)
    by_review = Ship.waiting.joins(:project).group("projects.review_status").pluck("projects.review_status", Arel.sql("COUNT(*)"), Arel.sql("MIN(ships.submitted_at)"))
    orders = Order.where(status: %w[requested on_hold]).group(:status).count
    Result.new(
      ships: by_review.sum { |_, count, _| count }, ships_flagged: by_review.sum { |status, count, _| status == "flagged" ? count : 0 },
      oldest_at: by_review.filter_map { |_, _, oldest| oldest }.min,
      # Flags are standing staff notes about a project, so every flagged project counts, shipped or not.
      flagged_projects: Project.where(review_status: "flagged").count,
      orders_requested: orders.fetch("requested", 0), orders_held: orders.fetch("on_hold", 0),
      merch_requested: (MerchClaim.where(status: "requested").count if Features.enabled?(:merch_track)),
      unified: (unified if Features.enabled?(:unified_airtable)), r2: R2Deletion.stuck.count, nps: (nps_sync if Features.enabled?(:nps))
    )
  end

  private

  # Rows Airtable refused or nobody can settle without looking, and one more for a halted push.
  def unified
    counts = UnifiedYsws::Push.counts
    counts.fetch(:failed, 0) + counts.fetch(:needs_review, 0) + (UnifiedYsws::Push.health ? 1 : 0)
  end

  def nps_sync = NpsAirtablePush.where(status: %w[failed needs_review]).count + (Nps::AirtablePush.health ? 1 : 0)
end
