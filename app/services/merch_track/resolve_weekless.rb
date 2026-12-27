module MerchTrack
  # The boss chain cutover leaves a claim an old pod wrote (a boss, no `week_starts_on`) untouched when the same person already holds that
  # week with a claim a new pod wrote (Bosses::Cutover, `claims_conflicting`). The unique index on (user, week) means the old row cannot take
  # the week, and release 2 refuses to run while any claim has none, so staff resolve each one here, one at a time.
  #
  # With a clash, the claim with the furthest progress is kept (fulfilled, then requested, then cancelled; a tie keeps the newer one) and the
  # other is deleted, but ONLY if it is not fulfilled: a fulfilled claim means something was sent, so it is never deleted and the resolve is
  # refused for staff to sort out by hand. Without a clash the claim takes its boss's first day as its week. Idempotent: a claim that
  # already has a week changes nothing. The boss's day is read in SQL because the models ignore both `boss_id` and `bosses.starts_on`
  # (the contract release drops them).
  class ResolveWeekless
    Refused = Class.new(Error)

    # outcome is :week_set, :duplicate_removed or :unchanged; kept_id is the claim that holds the week afterwards.
    Result = Data.define(:outcome, :kept_id, :removed_id)
    # One line of the staff list: the claim, the week its boss gives it (nil when it has no boss), and the claim already holding that week.
    Pending = Data.define(:claim, :week, :partner)

    PROGRESS = { "fulfilled" => 2, "requested" => 1, "cancelled" => 0 }.freeze
    LIST_LIMIT = 100

    class << self
      def call(...) = new(...).call

      def pending
        rows = connection.select_rows(<<~SQL.squish)
          SELECT merch_claims.id, bosses.starts_on FROM merch_claims LEFT JOIN bosses ON bosses.id = merch_claims.boss_id
          WHERE merch_claims.week_starts_on IS NULL ORDER BY merch_claims.id LIMIT #{LIST_LIMIT}
        SQL
        claims = MerchClaim.includes(:user).where(id: rows.map(&:first)).index_by(&:id)
        weeks = rows.to_h { |id, starts_on| [ id.to_i, friday(starts_on) ] }
        # One query for every claim in the way, not one per row.
        holders = MerchClaim.where(user_id: claims.values.map(&:user_id).uniq, week_starts_on: weeks.values.compact.uniq).index_by { |held| [ held.user_id, held.week_starts_on ] }
        claims.values.sort_by(&:id).map do |claim|
          week = weeks[claim.id]
          Pending.new(claim: claim, week: week, partner: week && holders[[ claim.user_id, week ]])
        end
      end

      # The boss's first day as a Date, or nil: no boss, no day, or a day that is not a Friday (the database refuses any other as a week).
      def friday(starts_on)
        date = starts_on && Date.iso8601(starts_on.to_s)
        date if date&.wday == Game::Weeks::START_WDAY
      end

      def count = connection.select_value("SELECT COUNT(*) FROM merch_claims WHERE week_starts_on IS NULL").to_i

      def connection = ActiveRecord::Base.connection
    end

    def initialize(claim_id:, by:)
      @claim_id = claim_id
      @by = by
    end

    def call
      raise Unavailable unless Features.enabled?(:merch_track)
      raise Refused, "Only an admin can resolve a claim." unless @by&.admin?

      user_id = MerchClaim.where(id: @claim_id).pick(:user_id)
      return Result.new(outcome: :unchanged, kept_id: nil, removed_id: nil) unless user_id

      User.find(user_id).with_lock { resolve(MerchClaim.lock.find_by(id: @claim_id)) }
    end

    private

    def resolve(claim)
      return Result.new(outcome: :unchanged, kept_id: claim&.id, removed_id: nil) if claim.nil? || claim.week_starts_on

      week = boss_week(claim) or raise Refused, "This claim has no boss with a Friday start to take a week from. Set its week by hand."
      partner = MerchClaim.lock.find_by(user_id: claim.user_id, week_starts_on: week)
      partner ? merge(claim, partner, week) : set_week(claim, week)
    end

    def merge(claim, partner, week)
      keep, drop = [ claim, partner ].sort_by { |row| [ PROGRESS.fetch(row.status), row.claimed_at, row.id ] }.reverse
      if drop.fulfilled? || drop.fulfilled_at
        raise Refused, "Not resolved: the claim that would be removed was already fulfilled, and a fulfilled claim is never deleted. " \
                       "Sort the two out with the team by hand."
      end

      drop.delete # first: the week is unique per person, so the old claim can only take it once the other row is gone
      MerchClaim.where(id: keep.id).update_all(week_starts_on: week, updated_at: Time.current) if keep.id == claim.id
      Result.new(outcome: :duplicate_removed, kept_id: keep.id, removed_id: drop.id)
    end

    # update_all, not update!: a boss week from before the event began would fail the model's "week of the event" check, and the claim
    # still has to lose its NULL for release 2. The database insists it is a Friday.
    def set_week(claim, week)
      MerchClaim.where(id: claim.id).update_all(week_starts_on: week, updated_at: Time.current)
      Result.new(outcome: :week_set, kept_id: claim.id, removed_id: nil)
    end

    def boss_week(claim)
      starts_on = self.class.connection.select_value(<<~SQL.squish)
        SELECT bosses.starts_on FROM merch_claims JOIN bosses ON bosses.id = merch_claims.boss_id WHERE merch_claims.id = #{claim.id.to_i}
      SQL
      self.class.friday(starts_on)
    end
  end
end
