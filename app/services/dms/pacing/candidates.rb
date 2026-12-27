module Dms
  module Pacing
    # Every message that could be due for this player right now, from the current state (not from events). Each message's own module says whether its need is true and
    # builds the Candidate; the engine's own checks (switched off, audience, preference, already offered, cooldown) drop the ones that cannot go. Work that is cheap
    # runs on every pass; asking GitHub what is uncommitted runs after a sync only (a tick every 15 minutes must not ask GitHub about every player).
    module Candidates
      module_function

      def gather(state, trigger)
        list = [ ShipLadder.candidate(state), Dms::StreakSaver.candidate(state), Dms::LinkNudge.candidate(state), Dms::PluginSetup.candidate(state), Dms::GettingStarted.candidate(state),
                 Dms::Milestones.candidate(state), Dms::Cheer.candidate(state) ]
        list << Dms::CommitShipReminder.commit_candidate(state) if trigger == :sync
        list.compact.select { |candidate| sendable?(state, candidate) }
      end

      # What the engine would say to this offer, ignoring the intro gate (the decider reports that one itself).
      def sendable?(state, candidate)
        _message, reason = Dms::Engine.check(user: state.user, key: candidate.key, subject_key: candidate.subject_key, now: state.now)
        reason.nil?
      end
    end
  end
end
