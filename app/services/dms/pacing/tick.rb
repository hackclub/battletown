module Dms
  module Pacing
    # The 15-minute pass (rake dms:decide). Walks the players that could need a time-driven message and runs the decider for each, with trigger :tick. Which players:
    # onboarded, with a Slack id, not muted, and with coding in the last two days (a ship clock, a streak or a night coder to catch). It never calls
    # GitHub (the commit message waits for the next sync), and a player near the coin line is synced first (Decider#request_sync_near_line, at most once a minute).
    # Prunes old decision rows once a day.
    class Tick
      Result = Data.define(:scanned, :offered, :swallowed)

      def self.call(now: Time.current) = new(now).call

      def initialize(now) = @now = now

      def call
        return Result.new(scanned: 0, offered: 0, swallowed: 0) unless Pacing.enabled?

        scanned = offered = 0
        candidates.find_each do |user|
          scanned += 1
          result = begin
            Decider.call(user, now: @now, trigger: :tick, enabled: true)
          rescue StandardError => error
            Rails.error.report(error, handled: true, severity: :error, context: { step: "dms.tick" })
            nil
          end
          offered += 1 if result&.send
        end
        prune
        Result.new(scanned: scanned, offered: offered, swallowed: DmDecision.swallowed.where(ran_at: @now - 1.day..).count)
      end

      private

      def candidates
        User.onboarded.where.not(slack_id: [ nil, "" ]).where(dm_muted_at: nil)
          .where(id: HourEntry.where(recorded_at: (@now - 2.days)..).select(:user_id))
      end

      def prune
        return unless @now.min < 15

        DmDecision.where(ran_at: ...(@now - Config.current.decisions_keep_days.days)).delete_all
      end
    end
  end
end
