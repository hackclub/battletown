module Dms
  # The pacing of engine DMs: WHEN a message goes, how often, and which one. See docs/dm-pacing-proposal-2026-12-09.md.
  #
  #   Decider        one decision per player, from the player's state right now (after each sync and on a 15-minute tick), never from a queue of events
  #   State          what is true about the player (ship clock, session, streak, the live card, how tired they are ...)
  #   Candidates     the messages that could be due, each from its own module (ShipLadder, Dms::StreakSaver, Dms::CommitShipReminder ...)
  #   Quiet          quiet hours, the weekend end, the night-owl rule and the pre-quiet slot
  #   Fatigue        Normal, Quiet and Critical-only, from how the player treats the comfort messages
  #   Living         the one live card: edit in place, retire a met need, strip a replaced card
  #   Recheck        "still true?" at send time and for the live card
  #   Tick           the 15-minute pass over players that can need a time-driven message (rake dms:decide)
  #
  # It replaces the old global caps (one a day, five a week, an hour apart), which swallowed the ship reminder behind a cheer.
  module Pacing
    module_function

    # Whether any message pacing could send is switched on (the intro is event-driven, so it does not count). While none is, nothing runs and nothing is logged.
    def enabled? = DmMessage.where(enabled: true).where.not(key: Dms::Intro::KEY).exists?
  end
end
