module Dms
  module Pacing
    # "Still true?" for a message, asked at the two moments that matter: just before a queued message is sent (Notifications::Dispatcher vetoes one that is no longer
    # true, so a reminder planned an hour ago never goes out after the thing happened) and for a live card in Slack (a card whose need is met is turned into a one-line
    # result). Reads the same State the decider reads, so the two can never disagree. A guess is never acted on: when GitHub cannot say what is uncommitted, the card
    # stays as it is.
    module Recheck
      Verdict = Data.define(:true_now, :note)

      module_function

      # The reason code to cancel a queued dm row with, or nil to send it. Intro and delight messages are always still true.
      def veto(row, user, now:)
        send = DmSend.includes(:dm_message).find_by(id: row.subject_id, user_id: user.id)
        return nil unless send && !send.test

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
        else Verdict.new(true, nil)
        end
      end

      def commit(send, state)
        project = state.project
        return Verdict.new(false, "Committed ✓ Thanks, that work is safe now.") unless project && send.subject_key.start_with?("commit:#{project.id}:#{state.last_ship_id}:")

        result = state.next_step
        return Verdict.new(true, nil) unless result.certain?

        done = !result.uncommitted_seconds.positive? || Dms::CommitShipReminder.commit_boundary(state.user, project).to_s != send.subject_key.split(":").last
        text = send.vars["uncommitted_text"].presence
        Verdict.new(!done, text ? "Committed ✓ #{text} of coding is safe." : "Committed ✓ Thanks, that work is safe now.")
      end

      def ship(send, state)
        project = state.project
        shipped = !(project && state.can_ship? && send.subject_key.start_with?("#{ShipLadder.cycle_prefix(state)}:"))
        Verdict.new(!shipped, shipped_note(state))
      end

      # What the card turns into once the ship was sent: whether it went before the coin rate started to fall.
      def shipped_note(state)
        ship = Ship.window_taken.where(user_id: state.user.id).order(:id).last
        kept = ship && ship.coded_seconds <= state.game.deflation_start_seconds
        kept ? "Ship sent ✓ You kept the full rate." : "Ship sent ✓ Shipping early keeps reviews quick."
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

      def plugin(send, state)
        arrived = HourEntry.where(user_id: state.user.id, source: "hackatime").exists?
        Verdict.new(!arrived, "Hackatime time is arriving ✓ Nice, you're set up.")
      end
    end
  end
end
