module Dms
  module Pacing
    # One decider per player at a time. The after-sync job and the 15-minute tick can reach the same player together, and two runs would otherwise pick two
    # different messages. A session-level Postgres advisory lock (no transaction held open across the Slack calls); a run that finds the player busy does nothing,
    # because the run that holds the lock is already deciding from the same state.
    module Lock
      module_function

      def with(user)
        key = Zlib.crc32("dms_pacing:#{user.id}")
        connection = ActiveRecord::Base.connection
        return nil unless connection.select_value("SELECT pg_try_advisory_lock(#{key})")

        begin
          yield
        ensure
          connection.execute("SELECT pg_advisory_unlock(#{key})")
        end
      end
    end
  end
end
