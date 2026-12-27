module Dms
  module Pacing
    # One message the decider is considering for a player: what it would offer (`Dms::Engine.offer` arguments) and what the rules need to know about it.
    #
    #   key / lane      the DmMessage and its lane (critical, comfort, delight)
    #   need            what it asks the player to do (:ship, :streak, :commit, :link, :plugin, :delight): messages with the same need replace each other
    #   subject_key     what it is about (a repeat of the same subject is never offered twice)
    #   vars / buttons_vars   the copy values; extras are what pacing adds around the copy (see Dms::Pacing::Extras)
    #   idle_only       waits for the player to stop coding (a helpful or delight message; the ship steps never wait)
    #   step / merged   a ship step (1 to 3) / the keys folded into this message
    Candidate = Data.define(:key, :lane, :need, :subject_key, :vars, :buttons_vars, :idle_only, :step, :extras, :merged, :bump, :meta) do
      def self.build(key:, lane:, need:, subject_key:, vars: {}, buttons_vars: {}, idle_only: false, step: nil, extras: {}, merged: [], bump: false, meta: {})
        new(key: key.to_s, lane: lane.to_s, need: need, subject_key: subject_key.to_s, vars: vars, buttons_vars: buttons_vars, idle_only: idle_only, step: step,
            extras: extras, merged: merged, bump: bump, meta: meta)
      end

      def critical? = lane == "critical"

      def delight? = lane == "delight"

      def comfort? = lane == "comfort"

      def to_log = { "key" => key, "lane" => lane, "need" => need.to_s, "subject" => subject_key, "step" => step, "merged" => merged }.compact
    end
  end
end
