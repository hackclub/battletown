module ShipEvents
  # The staff page's numbers for one event (/admin/ship_event): everyone with a counted ship in the window, sorted into the same states a player sees
  # (ShipEvents::Progress.state_for, the one rule). Staff only, so a pass over the window's ships is fine (one grouped query plus the claims and grants).
  #
  #   standings = ShipEvents::Standings.for(event)
  #   standings.counts   # { people: 12, earned: 3, claimed: 4, granted: 1 }
  #   standings.earned   # users who have earned it and not claimed it (granted ones included)
  #   standings.claimed  # users who claimed it
  class Standings
    SQL = <<~SQL.squish.freeze
      SELECT user_id, COALESCE(SUM(coded_seconds), 0) AS shipped
      FROM ships
      WHERE status IN ('submitted', 'approved') AND submitted_at >= :starts_at AND submitted_at < :ends_at
      GROUP BY user_id
    SQL

    def self.for(event) = new(event)

    def initialize(event)
      @event = event
      load
    end

    attr_reader :counts

    def earned = @earned
    def claimed = @claimed

    private

    def load
      sums = ActiveRecord::Base.connection.select_rows(ActiveRecord::Base.sanitize_sql_array([ SQL, { starts_at: @event.starts_at, ends_at: @event.ends_at } ]))
                 .to_h { |user_id, shipped| [ user_id.to_i, shipped.to_i ] }
      granted = @event.grants.pluck(:user_id)
      claimed_ids = Order.where(kind: "event_sticker", idempotency_key: @event.order_key).pluck(:user_id)
      ids = (sums.keys + granted + claimed_ids).uniq
      states = ids.to_h do |id|
        [ id, Progress.state_for(shipped: sums.fetch(id, 0), goal: @event.goal_seconds, granted: granted.include?(id), claimed: claimed_ids.include?(id)) ]
      end
      users = User.where(id: ids).index_by(&:id)
      pick = ->(state) { states.select { |_, value| value == state }.keys.filter_map { |id| users[id] }.sort_by(&:id) }
      @earned = pick.call(:earned)
      @claimed = pick.call(:claimed)
      @counts = { people: sums.size, earned: @earned.size, claimed: @claimed.size, granted: granted.size }
    end
  end
end
