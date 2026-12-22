module Dms
  module Pacing
    # "Still true?" for a message, asked at the two moments that matter: just before a queued message is sent (Notifications::Dispatcher vetoes one that is no longer
    # true, so a reminder planned an hour ago never goes out after the thing happened) and for a live card in Slack (a card whose need is met is turned into a one-line
    # result). Reads the same State the decider reads, so the two can never disagree. A guess is never acted on: when GitHub cannot say what is uncommitted, the card
    # stays as it is.
    module Recheck
      Verdict = Data.define(:true_now, :note)

      # What a card turns into once the player did it: the fact and nothing more (Armand, 2026-12-16: no claim about the rate, reviews or the work being safe).
      SHIPPED = "Ship sent ✓".freeze
      COMMITTED = "Committed ✓".freeze

      module_function

      # The reason code to cancel a queued dm row with, or nil to send it. Intro and delight messages are always still true.
      def veto(row, user, now:)
        send = DmSend.includes(:dm_message).find_by(id: row.subject_id, user_id: user.id)
        return nil unless send && !send.test
        return "daily_cap" if DailyCap.breaks_at_send?(send, now: now)

        verdict = verdict(send, State.new(user, now: now))
        verdict.true_now ? nil : "no_longer_true"
      end

      def verdict(send, state)
        case send.dm_message.key
        when Dms::CommitShipReminder::COMMIT_KEY then commit(send, state)
        when *ShipLadder::KEYS.values then ship(send, state)
        when Dms::StreakSaver::KEY then streak(send, state)
        when Dms::LinkNudge::KEY then link(send, state)
        when Dms::PluginSetup::KEY then plugin(send, state)
        when Dms::GettingStarted::KEY then getting_started(send, state)
        else Verdict.new(true, nil)
        end
      end

      def commit(send, state)
        project = state.project
        return Verdict.new(false, COMMITTED) unless project && send.subject_key.start_with?("commit:#{project.id}:#{state.last_ship_id}:")

        result = state.next_step
        return Verdict.new(true, nil) unless result.certain?

        done = !result.uncommitted_seconds.positive? || Dms::CommitShipReminder.commit_boundary(state.user, project).to_s != send.subject_key.split(":").last
        Verdict.new(!done, COMMITTED)
      end

      def ship(send, state)
        project = state.project
        shipped = !(project && state.can_ship? && send.subject_key.start_with?("#{ShipLadder.cycle_prefix(state)}:"))
        Verdict.new(!shipped, SHIPPED)
      end

      def streak(send, state)
        same_day = send.vars["date"] == state.today.iso8601
        return Verdict.new(false, "That evening is over. A new day starts fresh.") unless same_day

        counted = state.streak.quick_today_met
        Verdict.new(!counted, "Today counts ✓ Your streak is safe.")
      end

      def link(send, state)
        linked = state.user.hackatime_links.real.exists?
        Verdict.new(!linked, "You're all set ✓ Your hours count from here.")
      end

      ARRIVED = "Hackatime time is arriving ✓ Nice, you're set up.".freeze

      def plugin(send, state)
        arrived = Dms::PluginSetup.hackatime_time?(state.user)
        Verdict.new(!arrived, ARRIVED)
      end

      # A conversation the player has started is never turned into a line because their time arrived (they may be mid-answer, or about to press "Check if it
      # works"); only a card they never touched is, the same way the plugin message is.
      def getting_started(send, state)
        return Verdict.new(true, nil) if Dms::GettingStarted.opened?(send)

        plugin(send, state)
      end
    end
  end
end
