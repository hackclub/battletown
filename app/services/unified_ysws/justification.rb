module UnifiedYsws
  # The hours justification Battletown sends to the Unified YSWS DB, written for the handbook's standard ("Override Hours Spent Justification"): someone
  # who was not in the review can read it, follow its links and numbers and reach the same conclusion. Specific, checkable facts in plain prose, no
  # encouragement, nothing aimed at the user. It uses only what Battletown stored when the ship was decided (the ship's own columns and
  # `review_record`, see Ships::ReviewCarry.facts); a figure that was not stored is left out, never guessed, and nothing here calls GitHub, Hackatime or Lapse.
  #
  #   deflation   the "Justification - Deflation Justification" field: from how many hours to how many, and why
  #   additional  the "Justification - Additional Justification" field: two paragraphs. First, who reviewed (their Hack Club Auth first name), when, and the hours
  #               approved of the Hackatime time coded. Second, the commits, the AI and art figures, any override, whether anything was cut, and the Lapse figures.
  #               Row.with_reference adds the Battletown reference as a third paragraph when no Ship ID column is mapped.
  #   alternate   the "Justification - Alternate Tracking Method" field: only when Lapse time was counted
  module Justification
    ART_CAP_PERCENT = Ships::Limits::ART_CAP_PERCENT

    module_function

    # nil when nothing was cut. A reason is always stored when the hours are lowered (Ships::Approve), so the text after "Reason:" is the reviewer's
    # own; a ship approved before that held only the limits' sentence, or nothing.
    def deflation(ship)
      approved = Row.hours(ship)
      coded = (ship.coded_seconds.to_i / 3600.0).round(2)
      return unless approved < coded

      reason = ship.approved_hours_reason.presence || Ships::Limits.for(ship).reason
      base = "Deflated from #{Row.hours_text(coded)} to #{Row.hours_text(approved)}."
      reason ? "#{base} Reason: #{reason}" : "#{base} No reason was recorded when it was approved."
    end

    def additional(ship)
      approved = Row.hours(ship)
      coded = (ship.coded_seconds.to_i / 3600.0).round(2)
      limits = Ships::Limits.for(ship)
      record = ship.review_record.is_a?(Hash) ? ship.review_record : {}
      facts = record["facts"].is_a?(Hash) ? record["facts"] : {}
      opening = "Reviewed in Battletown#{reviewer_text(ship)} on #{Row.us_date(ship.reviewed_at.utc.to_date)}. Approved #{Row.hours_text(approved)} of the #{Row.hours_text(coded)} of Hackatime time " \
                "coded on this project from #{Row.us_date(ship.window_start_date)} to #{Row.us_date(ship.window_end_date)}. Each Battletown ship counts only the time " \
                "since the project's previous ship."
      details = [ commits_text(facts, approved), ai_text(ship, limits), art_text(limits), overrides_text(ship),
                  ("No deflation was applied." unless approved < coded), lapse_text(ship, limits) ]
      [ opening, details.compact.join(" ").gsub(" \n", "\n").strip.presence ].compact.join("\n\n")
    end

    # nil unless Lapse time was counted on this ship (Hackatime only otherwise, and the field stays empty).
    def alternate(ship)
      limits = Ships::Limits.for(ship)
      return unless limits.lapse_recorded.positive? && limits.lapse_recorded > limits.lapse_cut

      "Hackatime for coding time, plus Lapse recordings: #{lapse_figures(limits)}#{recordings_link(ship)}"
    end

    def reviewer_text(ship)
      reviewer = ship.reviewer
      name = reviewer&.first_name.to_s.strip.presence || reviewer&.display_name.to_s.split.first
      name ? " by #{name}" : ""
    end

    def commits_text(facts, approved)
      count = facts["commits"]
      return unless count

      noun = count == 1 ? "commit" : "commits"
      rate = approved.positive? ? " (#{format('%.1f', count / approved).sub(/\.0\z/, '')} per approved hour)" : ""
      source = facts["commits_self_reported"] ? " The user does not use GitHub: these are the times they pressed \"I've committed\", not GitHub commits." : ""
      "#{count} #{noun} by the user for this ship#{rate}.#{source}"
    end

    # The AI figure counts at a third of its time (Ships::Limits). Nothing when Hackatime gave none and the reviewer set none.
    def ai_text(ship, limits)
      return unless limits.ai_known?

      return "Hackatime reported no AI coding time." unless limits.ai_coding.positive?

      text = "AI coding time is #{hrs(limits.ai_coding)} of the coded time (#{(limits.ai_coding * 100.0 / [ limits.coded, 1 ].max).round}%), counted at a third."
      if limits.ai_raised?
        reason = ship.reviewer_ai_reason.to_s.strip
        text += " Hackatime reported #{hrs(limits.hackatime_ai)}; the reviewer raised it#{": #{reason}" if reason.present?}#{'.' unless reason.match?(/[.!?]\z/)}"
      end
      text
    end

    def art_text(limits)
      return unless limits.art_known? && limits.art.positive?

      text = "Art time (designing and Lapse) is #{hrs(limits.art)} of the coded time, counted up to #{ART_CAP_PERCENT}% of the approved hours"
      text += limits.art_cut.positive? ? ", so #{hrs(limits.art_cut)} of it was not counted" : ""
      text += limits.art_raised? ? ". The reviewer set this figure; Hackatime had #{hrs(limits.hackatime_art)}" : ""
      "#{text}."
    end

    # Battletown keeps the Lapse totals of the ship (what Lapse recorded, what the reviewer counted as art, as coding, and not at all), not each
    # recording's minutes, so the totals are what is said here, with the user's recordings to open.
    def lapse_text(ship, limits)
      return unless limits.lapse_recorded.positive?

      "Lapse: #{lapse_figures(limits)}#{recordings_link(ship)}"
    end

    def lapse_figures(limits)
      parts = []
      parts << "#{hrs(limits.lapse)} counted as art" if limits.lapse.positive?
      parts << "#{hrs(limits.lapse_coding)} counted as coding" if limits.lapse_coding.positive?
      parts << "#{hrs(limits.lapse_cut)} not counted (the reviewer found it was not work on this project)" if limits.lapse_cut.positive?
      "#{hrs(limits.lapse_recorded)} of Lapse recordings in the coded time, of which #{parts.join(', ')}."
    end

    def recordings_link(ship)
      url = Telescreen.lapse_review_url(ship.user)
      url.to_s.start_with?("https://") ? "\nThe user's recordings: #{url}" : ""
    end

    def overrides_text(ship)
      overrides = ship.approval_overrides.is_a?(Hash) ? ship.approval_overrides : {}
      return if overrides.empty?

      "Approved although a check had flagged it: #{overrides.map { |key, reason| "#{key.to_s.humanize.downcase} (#{reason})" }.join('; ')}."
    end

    def hrs(seconds) = Row.hours_text((seconds / 3600.0).round(2))
  end
end
