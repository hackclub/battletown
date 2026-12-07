module Ships
  # The most hours a ship can be approved for under the handbook's AI limit, ported from Savepoint's Ship::Limits (hackclub/savepoint,
  # app/models/ship/limits.rb), in seconds. "ai coding" time is part of the coded time and counts at a third. Unknown AI time (nil) cuts nothing.
  # The reviewer may raise the AI figure above Hackatime's (reviewer_ai_hours); the larger of the two is used, never more than was coded.
  #
  #   coded 10 h, ai coding 3 h: coding cap 10 - 3 * 2/3 = 8 h
  class Limits
    # Under this many hours apart is rounding, not a cut (Savepoint's ROUNDING_GAP).
    ROUNDING_GAP_SECONDS = (0.05 * 3600).to_i

    attr_reader :coded, :hackatime_ai, :ai_coding, :art, :lapse

    ART_CAP_PERCENT = 30

    def self.for(ship) = new(coded_seconds: ship.coded_seconds, ai_coding_seconds: ship.ai_coding_seconds, art_seconds: ship.art_seconds, lapse_seconds: ship.lapse_seconds, reviewer_ai_hours: ship.reviewer_ai_hours)

    def initialize(coded_seconds:, ai_coding_seconds:, art_seconds: nil, lapse_seconds: nil, reviewer_ai_hours: nil)
      @coded = [ coded_seconds.to_i, 0 ].max
      @reviewer_ai = reviewer_ai_hours && (reviewer_ai_hours.to_d * 3600).to_i
      @ai_known = !ai_coding_seconds.nil? || !@reviewer_ai.nil?
      @hackatime_ai = [ ai_coding_seconds.to_i, @coded ].min
      @ai_coding = [ [ ai_coding_seconds.to_i, @reviewer_ai || 0 ].max, @coded ].min
      @art_known = !art_seconds.nil?
      # As Savepoint: art (designing and Lapse) is part of the coded time, and what AI coding leaves of it is all it can be.
      @art = [ [ art_seconds.to_i, @coded - @ai_coding ].min, 0 ].max
      @lapse = lapse_seconds.nil? || !@art_known ? 0 : [ lapse_seconds.to_i, @art ].min
    end

    def ai_known? = @ai_known
    def ai_raised? = ai_coding - hackatime_ai >= 36
    def art_known? = @art_known
    def coding = coded - art
    # Coding less two thirds of its AI time.
    def coding_cap = [ coding - (ai_coding * 2 / 3.0).ceil, 0 ].max
    # Art at ART_CAP_PERCENT of coding plus art.
    def art_max = (coding_cap * ART_CAP_PERCENT / (100 - ART_CAP_PERCENT).to_f).floor
    def art_allowed = [ art, art_max ].min
    def ai_cut = coding - coding_cap
    def art_cut = art - art_allowed
    # The most that can be approved, in whole seconds (rounded down, so it never passes a limit).
    def most = coding_cap + art_allowed
    def cut? = coded > most
    # More than a third of what was coded is AI: the review rejects it ("AI use over a third").
    def over_third? = ai_coding * 3 > coded
    # A figure within a rounding of the most is the most.
    def top?(seconds) = most - seconds < ROUNDING_GAP_SECONDS

    # Why the limits cut, for the stored reason. nil when they cut nothing.
    def reason = [ ai_reason, art_reason ].compact.join(" ").presence

    def ai_reason
      return unless ai_cut.positive?

      if ai_raised?
        "Hackatime has #{hrs(hackatime_ai)} of AI coding on this game, and the reviewer raised it to #{hrs(ai_coding)}, which counts at a third (#{hrs(ai_coding / 3.0)})."
      else
        "Hackatime has #{hrs(ai_coding)} of AI coding on this game, which counts at a third (#{hrs(ai_coding / 3.0)})."
      end
    end

    def art_reason
      return unless art_cut.positive?

      "Hackatime has #{hrs(art)} of art (designing and Lapse), which counts at most #{ART_CAP_PERCENT}% of the approved hours (#{hrs(art_allowed)})."
    end

    # 5.71, or 4 rather than 4.0
    def self.format(seconds) = (seconds / 3600.0).round(2).to_s.sub(/\.0\z/, "")

    private

    def hrs(seconds)
      text = self.class.format(seconds)
      "#{text} #{text == '1' ? 'hr' : 'hrs'}"
    end
  end
end
