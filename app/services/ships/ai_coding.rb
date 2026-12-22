module Ships
  # Asks Hackatime for the ship's "ai coding" seconds on its projects over its window, once while it waits for review, and keeps it (ported from
  # Savepoint's Ship#fetch_hackatime_categories! and Hackatime.category_seconds). Unknown stays nil, and the review page then cuts nothing.
  module AiCoding
    CATEGORY = "ai coding".freeze
    LAPSE_CATEGORY = "timelapsing".freeze

    module_function

    def fetch!(ship, client_factory: ->(connection) { Hackatime::Client.new(connection) })
      return unless ship.status_submitted? && (ship.ai_coding_seconds.nil? || ship.art_seconds.nil? || ship.lapse_seconds.nil?)

      figures = live_figures(ship, client_factory: client_factory)
      return if figures.nil?
      return ship.update_columns(ai_coding_seconds: 0, art_seconds: 0, lapse_seconds: 0) if figures == :none

      ai, art, lapse = figures
      ship.update_columns(ai_coding_seconds: ai, art_seconds: art, lapse_seconds: (lapse if art))
    rescue Hackatime::Client::Error
      nil
    end

    # Hackatime's [ai coding, art, lapse] seconds for the ship's window and projects (art and lapse nil when either could not be read), :none when the ship names no
    # Hackatime project, or nil when Hackatime cannot be asked. Works for a draft too (the pre-ship warnings ask it before Send). Raises Hackatime::Client::Error.
    def live_figures(ship, client_factory: ->(connection) { Hackatime::Client.new(connection) })
      connection = ship.user.hackatime_connection
      return if connection.nil? || connection.needs_reconnect?

      names = ship.hackatime_projects.map(&:to_s).compact_blank
      return :none if names.empty?
      return if names.any? { |name| name.include?(",") } # filter_by_project splits on commas, so Hackatime can't be asked

      windows = HackatimeDayWindow.where(user_id: ship.user_id, local_date: ship.window_start_date..ship.window_end_date, hackatime_uid: connection.hackatime_uid.to_s)
      from = windows.minimum(:starts_at)
      to = windows.maximum(:ends_at)
      return if from.nil? || to.nil?

      # The day windows are whole days, but the ship's coded time starts after the previous ship's (Ships::Window), so a ship that shares its first date with the
      # previous one asks only for what came after that ship was sent. Otherwise its AI, art and Lapse figures would include the previous ship's time.
      cutoff = previous_cutoff(ship, names)
      from = [ from, cutoff ].max if cutoff && cutoff < to

      client = client_factory.call(connection)
      seconds = ->(category) do
        body = client.get_json("/api/v1/users/my/stats", start_date: from.utc.iso8601(3), end_date: (to - 0.001).utc.iso8601(3),
                               filter_by_project: names.join(","), filter_by_category: category, total_seconds: true)
        total = body["total_seconds"] || body.dig("data", "total_seconds")
        total&.to_i
      end
      ai = seconds.call(CATEGORY)
      designing = seconds.call("designing")
      lapse = seconds.call(LAPSE_CATEGORY)
      art = (designing + lapse unless designing.nil? || lapse.nil?)
      [ ai, art, lapse ]
    end

    # When the previous counting ship on one of `names` was sent, if it ends on this ship's first date (the date they share): its time is on that ship, and a row recorded
    # after that moment belongs to this one (the same cut Ships::Window makes). Nil when no ship shares the date.
    def previous_cutoff(ship, names)
      Ship.window_taken.where(user_id: ship.user_id, window_end_date: ship.window_start_date).where.not(id: ship.id).then { |scope| ship.id ? scope.where("ships.id < ?", ship.id) : scope }
          .select { |other| other.hackatime_projects.empty? ? other.project_id == ship.project_id : (other.hackatime_projects & names).any? }
          .filter_map(&:submitted_at).max
    end

    # The slider's two draggable handles: the reviewer's AI figure (never below Hackatime's) and art figure (either way). A figure equal to Hackatime's
    # clears the reviewer's. The "what looked AI-generated" words are saved with it when given; approving a raised figure needs them (Ships::Approve).
    # Returns true, or false with errors on the ship.
    def set_reviewer_figures!(ship, ai_hours:, art_hours:, ai_reason: nil, lapse_hours: :keep, lapse_coding_hours: :keep)
      unless ship.status_submitted?
        ship.errors.add(:base, "Only a ship in review takes this")
        return false
      end
      top = ship.coded_seconds / 3600.0
      hackatime_ai = ship.ai_coding_seconds.to_i / 3600.0
      ai = Float(ai_hours.to_s, exception: false)
      art = Float(art_hours.to_s, exception: false)
      if ai.nil? || art.nil? || !ai.finite? || !art.finite?
        ship.errors.add(:base, "Enter hours as numbers")
        return false
      end
      ai = [ [ ai, hackatime_ai ].max, top ].min.round(2)
      art = [ [ art, 0 ].max, top - ai ].min.round(2)
      raised = ai - hackatime_ai >= 0.01
      art_h = ship.art_seconds&.then { |seconds| seconds / 3600.0 }
      art_raised = art_h.nil? ? art.positive? : (art - art_h).abs >= 0.01
      why = ai_reason.nil? ? ship.reviewer_ai_reason : ai_reason.to_s.squish
      ship.errors.add(:reviewer_ai_reason, "Up to #{Ship::REASON_MAX} characters") if why.to_s.length > Ship::REASON_MAX
      return false if ship.errors.any?

      attrs = { reviewer_ai_hours: (ai if raised), reviewer_ai_reason: (why.presence if raised), reviewer_art_hours: (art if art_raised) }
      attrs.merge!(lapse_figures(ship, lapse_hours, lapse_coding_hours)) unless lapse_hours == :keep && lapse_coding_hours == :keep
      return false if ship.errors.any?

      ship.update!(attrs)
      true
    end

    # The Lapse check's two figures, in hours: how much of the recorded Lapse time counts at all, and how much of that was coding rather than art. A figure
    # that equals the default (all of it, none of it) clears the reviewer's.
    def lapse_figures(ship, counted, coding)
      recorded = ship.lapse_seconds.to_i / 3600.0
      counted = counted == :keep ? (ship.reviewer_lapse_hours || recorded).to_f : Float(counted.to_s, exception: false)
      coding = coding == :keep ? ship.reviewer_lapse_coding_hours.to_f : Float(coding.to_s, exception: false)
      unless counted&.finite? && coding&.finite?
        ship.errors.add(:base, "Enter hours as numbers")
        return {}
      end
      counted = [ [ counted, 0 ].max, recorded ].min.round(2)
      coding = [ [ coding, 0 ].max, counted ].min.round(2)
      { reviewer_lapse_hours: (counted if (recorded - counted).abs >= 0.01), reviewer_lapse_coding_hours: (coding if coding >= 0.01) }
    end

    # Savepoint's Ship#set_reviewer_ai!: the reviewer sets AI coding above Hackatime's figure with what looked AI-generated; blank hours clear it.
    # Returns true, or false with errors on the ship.
    def set_reviewer_ai!(ship, value, reason)
      unless ship.status_submitted?
        ship.errors.add(:reviewer_ai_hours, "Only a ship in review takes this")
        return false
      end
      text = value.to_s.strip
      why = reason.to_s.squish
      if text.empty?
        ship.update!(reviewer_ai_hours: nil, reviewer_ai_reason: nil)
        return true
      end
      hours = Float(text, exception: false)
      hackatime = ship.ai_coding_seconds.to_i / 3600.0
      top = ship.coded_seconds / 3600.0
      if hours.nil? || !hours.finite?
        ship.errors.add(:reviewer_ai_hours, "Enter the AI coding hours, like 3.5")
      elsif hours < hackatime
        ship.errors.add(:reviewer_ai_hours, "Hackatime has #{Limits.format(ship.ai_coding_seconds.to_i)} h of AI coding, so it can't be less")
      elsif hours > top
        ship.errors.add(:reviewer_ai_hours, "Only #{Limits.format(ship.coded_seconds)} h were coded, so AI coding can't be more")
      end
      ship.errors.add(:reviewer_ai_reason, "Say what looked AI-generated") if why.empty?
      ship.errors.add(:reviewer_ai_reason, "Up to #{Ship::REASON_MAX} characters") if why.length > Ship::REASON_MAX
      return false if ship.errors.any?

      ship.update!(reviewer_ai_hours: hours.round(2), reviewer_ai_reason: why)
      true
    end
  end
end
