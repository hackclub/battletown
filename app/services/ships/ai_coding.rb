module Ships
  # Asks Hackatime how much of the ship's time on its projects over its window was "ai coding", Lapse and designing, once while it waits for review, and
  # keeps it. Unknown stays nil, and the review page then cuts nothing. The window ends when the ship was sent.
  #
  # The figures are a split of the total: each gap between heartbeats is counted once and belongs to one category. Never ask the stats endpoint for one
  # category's seconds (filter_by_category): it measures only the matching heartbeats and bridges the gaps between them, so a few AI heartbeats scattered
  # through a session take all the coding between them, and the categories add up to far more than was coded.
  module AiCoding
    # Editors such as Cursor send "coding" and "ai coding" heartbeats at the same instant. Hackatime's own split (project_time) then goes by which row it
    # stored last, so it only says whether there is any AI time; the figures kept are split here from the raw heartbeats, where a tied instant takes the
    # category that costs the player least, this order first: plain coding, designing, Lapse, AI.
    RANK = { coding: 0, designing: 1, lapse: 2, ai: 3 }.freeze
    HEARTBEAT_TIMEOUT = 120
    LAPSE_CLIP = /\([^()]*[^()\s][^()]*\)\z/
    # Coded days of raw heartbeats read; over this the figures are left unknown rather than loading the web process.
    MAX_DAYS = 120

    module_function

    def fetch!(ship, client_factory: Lapse.method(:hackatime_client))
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
    # Hackatime project, or nil when Hackatime cannot be asked. Works for a draft too (the pre-ship warnings ask it before Send; they only need the
    # AI figure, so they pass art: false, and the raw heartbeats are read for them only when the share is high enough to say something). Raises Hackatime::Client::Error.
    def live_figures(ship, client_factory: Lapse.method(:hackatime_client), art: true)
      connection = ship.user.hackatime_connection
      return if connection.nil? || connection.needs_reconnect?

      names = ship.hackatime_projects.map(&:to_s).compact_blank
      return :none if names.empty?
      return if names.any? { |name| name.include?(",") } # filter_by_project splits on commas, so Hackatime can't be asked

      windows = HackatimeDayWindow.where(user_id: ship.user_id, local_date: ship.window_start_date..ship.window_end_date, hackatime_uid: connection.hackatime_uid.to_s)
      from = windows.minimum(:starts_at)
      to = windows.maximum(:ends_at)
      return if from.nil? || to.nil?

      # The day windows run to the end of the day, but what was coded after the ship was sent is not on it.
      to = [ to, ship.submitted_at ].min if ship.submitted_at

      # The day windows are whole days, but the ship's coded time starts after the previous ship's (Ships::Window), so a ship that shares its first date with the
      # previous one asks only for what came after that ship was sent. Otherwise its AI, art and Lapse figures would include the previous ship's time.
      cutoff = previous_cutoff(ship, names)
      from = [ from, cutoff ].max if cutoff && cutoff < to

      client = client_factory.call(connection)
      # project_time takes whole epoch seconds, start included and end excluded. One second past the end, so it can only say more, never less.
      upper = client.get_json("/api/v1/authenticated/project_time", projects: names.join(","), start_date: from.to_f.ceil, end_date: to.to_i + 1)
      ai = upper["ai_seconds"]&.to_i
      lapse = upper["lapse_seconds"]&.to_i
      return if ai.nil? || lapse.nil?
      # Ties can only take AI time away, so a share the warnings would not mention needs no closer look.
      return [ ai, nil, nil ] if !art && ai < ship.coded_seconds * Ships::Warnings::Live::BADGE_SHARE

      # Only a yes or no: this figure bridges gaps, so it is never used as the designing time itself.
      designing = art ? stats_seconds(client, names, from, to, "designing") : 0
      return [ ai, 0, 0 ] if ai.zero? && lapse.zero? && designing == 0

      split = heartbeat_split(client, ship, names, from, to)
      return if split.nil?
      return [ split[:ai], nil, nil ] unless art

      [ split[:ai], split[:designing] + split[:lapse], split[:lapse] ]
    end

    def stats_seconds(client, names, from, to, category)
      body = client.get_json("/api/v1/users/my/stats", start_date: from.utc.iso8601(3), end_date: to.utc.iso8601(3),
                             filter_by_project: names.join(","), filter_by_category: category, total_seconds: true)
      (body["total_seconds"] || body.dig("data", "total_seconds"))&.to_i
    end

    # { ai:, lapse:, designing: } seconds on `names`, split the way project_time splits them (Hackatime's Heartbeatable#project_time_breakdown): gaps are
    # measured per project across all categories, each worth at most the timeout; a gap within the timeout belongs to the instant that opens it, a longer one
    # to the instant that starts the next session. An instant with several heartbeats takes the lowest RANK. nil when there are too many days to read.
    def heartbeat_split(client, ship, names, from, to)
      windows = HackatimeDayWindow.where(user_id: ship.user_id, local_date: ship.window_dates, hackatime_uid: ship.user.hackatime_connection.hackatime_uid.to_s).order(:starts_at).to_a
      return if windows.size > MAX_DAYS

      instants = Hash.new { |hash, name| hash[name] = {} }
      windows.each do |window|
        first = [ window.starts_at, from ].max.to_f
        last = [ window.ends_at - 0.001, to ].min.to_f
        next if last <= first

        Lapse.heartbeats_between(client, first, last, Lapse::SPLIT_DEPTH).each do |heartbeat|
          next unless heartbeat.is_a?(Hash) && names.include?(heartbeat["project"].to_s)

          time = Float(heartbeat["time"], exception: false)
          next unless time

          kind = kind_of_heartbeat(heartbeat)
          times = instants[heartbeat["project"].to_s]
          times[time] = kind if times[time].nil? || RANK[kind] < RANK[times[time]]
        end
      end

      seconds = { ai: 0.0, lapse: 0.0, designing: 0.0, coding: 0.0 }
      instants.each_value do |times|
        times.sort.each_cons(2) do |(opened, opening), (closed, closing)|
          gap = closed - opened
          seconds[gap > HEARTBEAT_TIMEOUT ? closing : opening] += [ gap, HEARTBEAT_TIMEOUT ].min
        end
      end
      seconds.except(:coding).transform_values(&:round)
    end

    # As Hackatime reads them: "ai coding" in any case with _ or - for spaces, and a Lapse clip is a timelapse beat whose entity ends "(clip id)".
    def kind_of_heartbeat(heartbeat)
      category = heartbeat["category"].to_s.strip.downcase
      return :ai if category.tr("_-", "  ") == "ai coding"
      return :designing if category == "designing"

      timelapse = category == Lapse::CATEGORY || heartbeat["type"].to_s.strip.casecmp?("timelapse")
      timelapse && heartbeat["entity"].to_s.strip.match?(LAPSE_CLIP) ? :lapse : :coding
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
