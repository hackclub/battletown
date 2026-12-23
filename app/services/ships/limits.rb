module Ships
  # The most hours a ship can be approved for under the handbook's AI limit, ported from Savepoint's Ship::Limits (hackclub/savepoint,
  # app/models/ship/limits.rb), in seconds. "ai coding" time is part of the coded time and counts at a third. Unknown AI time (nil) cuts nothing.
  # The reviewer may raise the AI figure above Hackatime's (reviewer_ai_hours); the larger of the two is used, never more than was coded.
  #
  #   coded 10 h, ai coding 3 h: coding cap 10 - 3 * 2/3 = 8 h
  class Limits
    # Under this many hours apart is rounding, not a cut (Savepoint's ROUNDING_GAP).
    ROUNDING_GAP_SECONDS = (0.05 * 3600).to_i

    # lapse: the counted Lapse time that stays art; lapse_recorded: all of it; lapse_cut: counted for nothing; lapse_coding: counted as coding.
    attr_reader :coded, :hackatime_ai, :hackatime_art, :ai_coding, :art, :lapse, :lapse_recorded, :lapse_cut, :lapse_coding

    ART_CAP_PERCENT = 30

    def self.for(ship) = new(coded_seconds: ship.coded_seconds, ai_coding_seconds: ship.ai_coding_seconds, art_seconds: ship.art_seconds, lapse_seconds: ship.lapse_seconds, reviewer_ai_hours: ship.reviewer_ai_hours, reviewer_art_hours: ship.reviewer_art_hours, reviewer_lapse_hours: ship.reviewer_lapse_hours, reviewer_lapse_coding_hours: ship.reviewer_lapse_coding_hours)

    def initialize(coded_seconds:, ai_coding_seconds:, art_seconds: nil, lapse_seconds: nil, reviewer_ai_hours: nil, reviewer_art_hours: nil, reviewer_lapse_hours: nil, reviewer_lapse_coding_hours: nil)
      @coded = [ coded_seconds.to_i, 0 ].max
      @reviewer_ai = reviewer_ai_hours && (reviewer_ai_hours.to_d * 3600).to_i
      @ai_known = !ai_coding_seconds.nil? || !@reviewer_ai.nil?
      @hackatime_ai = [ ai_coding_seconds.to_i, @coded ].min
      @ai_coding = [ [ ai_coding_seconds.to_i, @reviewer_ai || 0 ].max, @coded ].min
      # The reviewer may set the art figure either way (the slider's green handle); it replaces Hackatime's.
      @hackatime_art = art_seconds&.to_i
      art_seconds = (reviewer_art_hours.to_d * 3600).to_i unless reviewer_art_hours.nil?
      @art_known = !art_seconds.nil?
      # As Savepoint: art (designing and Lapse) is part of the coded time, and what AI coding leaves of it is all it can be.
      @art = [ [ art_seconds.to_i, @coded - @ai_coding ].min, 0 ].max
      @lapse_recorded = lapse_seconds.nil? || !@art_known ? 0 : [ lapse_seconds.to_i, @art ].min
      # Lapse is presumed to be art. The reviewer may count less of it (`lapse_cut`: not real recordings of this project, so it counts for nothing) and
      # may say some of what is left was coding (`lapse_coding`: it counts as coded hours, no longer under the art cap).
      counted = reviewer_lapse_hours.nil? ? @lapse_recorded : [ (reviewer_lapse_hours.to_d * 3600).to_i, @lapse_recorded ].min
      @lapse_cut = @lapse_recorded - counted
      @lapse_coding = [ (reviewer_lapse_coding_hours.to_d * 3600).to_i, counted ].min
      @art = [ @art - @lapse_cut - @lapse_coding, 0 ].max
      @lapse = counted - @lapse_coding
    end

    def ai_known? = @ai_known
    # art is net of the Lapse adjustments; the reviewer's own art figure (the slider's green handle) is gross.
    def gross_art = art + lapse_cut + lapse_coding
    def art_raised? = !@hackatime_art.nil? && (gross_art - @hackatime_art).abs >= 36
    def ai_raised? = ai_coding - hackatime_ai >= 36
    def art_known? = @art_known
    def coding = coded - art - lapse_cut
    # Coding less two thirds of its AI time.
    def coding_cap = [ coding - (ai_coding * 2 / 3.0).ceil, 0 ].max
    # Art at ART_CAP_PERCENT of coding plus art.
    def art_max = (coding_cap * ART_CAP_PERCENT / (100 - ART_CAP_PERCENT).to_f).floor
    def art_allowed = [ art, art_max ].min
    def ai_cut = coding - coding_cap
    def lapse_changed? = lapse_cut.positive? || lapse_coding.positive?
    def art_cut = art - art_allowed
    # The most that can be approved, in whole seconds (rounded down, so it never passes a limit).
    def most = coding_cap + art_allowed
    def cut? = coded > most
    # More than a third of what was coded is AI: the review rejects it ("AI use over a third").
    def over_third? = ai_coding * 3 > coded
    # A figure within a rounding of the most is the most.
    def top?(seconds) = most - seconds < ROUNDING_GAP_SECONDS

    # Why the limits cut, for the stored reason. nil when they cut nothing.
    def reason = [ lapse_reason, ai_reason, art_reason ].compact.join(" ").presence

    def lapse_reason
      return unless lapse_changed?

      parts = []
      parts << "#{hrs(lapse_cut)} of the #{hrs(lapse_recorded)} on Lapse was not counted." if lapse_cut.positive?
      parts << "#{hrs(lapse_coding)} of the Lapse time was coding, so it counts as coded hours." if lapse_coding.positive?
      parts.join(" ")
    end

    def ai_reason
      return unless ai_cut.positive?

      if ai_raised?
        "Hackatime has #{hrs(hackatime_ai)} of AI coding on this project, and the reviewer raised it to #{hrs(ai_coding)}, which counts at a third (#{hrs(ai_coding / 3.0)})."
      else
        "Hackatime has #{hrs(ai_coding)} of AI coding on this project, which counts at a third (#{hrs(ai_coding / 3.0)})."
      end
    end

    def art_reason
      return unless art_cut.positive?

      who = if art_raised? then "The reviewer set art to #{hrs(art)} (Hackatime has #{hrs(hackatime_art)})"
      elsif lapse_changed? then "That leaves #{hrs(art)} of art"
      else "Hackatime has #{hrs(art)} of art (designing and Lapse)"
      end
      "#{who}, which counts at most #{ART_CAP_PERCENT}% of the approved hours (#{hrs(art_allowed)})."
    end

    # 5.71, or 4 rather than 4.0
    def self.format(seconds) = (seconds / 3600.0).round(2).to_s.sub(/\.0\z/, "")

    private

    def hrs(seconds)
      "#{self.class.format(seconds)} h"
    end
  end
end
