module Hackatime
  # The order `hackatime:sync` visits players in: the one synced longest ago first (never synced before that), then by id. A run that the scheduler cuts short at its
  # time limit has still done the most overdue players, so over a few runs nobody is starved the way id order starves the last ones.
  module SyncOrder
    BATCH = 100

    module_function

    # Ids of the players with a working Hackatime link, in sync order; or just `only` (a user id) when it has one.
    def user_ids(only = nil)
      connections = HackatimeConnection.where(needs_reconnect: false)
      connections = connections.where(user_id: only) if only
      connections.order(Arel.sql("last_synced_at ASC NULLS FIRST"), :user_id).pluck(:user_id)
    end

    # Yields each user in the order of `ids` (loaded a batch at a time; a user deleted meanwhile is skipped).
    def each_user(ids)
      ids.each_slice(BATCH) do |slice|
        users = User.where(id: slice).index_by(&:id)
        slice.each { |id| yield users[id] if users[id] }
      end
    end
  end
end
