module Ships
  # Asks Hackatime for the ship's "ai coding" seconds on its projects over its window, once while it waits for review, and keeps it (ported from
  # Savepoint's Ship#fetch_hackatime_categories! and Hackatime.category_seconds). Unknown stays nil, and the review page then cuts nothing.
  module AiCoding
    CATEGORY = "ai coding".freeze
    LAPSE_CATEGORY = "timelapsing".freeze

    module_function

    def fetch!(ship, client_factory: ->(connection) { Hackatime::Client.new(connection) })
      return unless ship.status_submitted? && (ship.ai_coding_seconds.nil? || ship.art_seconds.nil? || ship.lapse_seconds.nil?)

      connection = ship.user.hackatime_connection
      return if connection.nil? || connection.needs_reconnect?

      names = ship.hackatime_projects.map(&:to_s).compact_blank
      return ship.update_columns(ai_coding_seconds: 0, art_seconds: 0, lapse_seconds: 0) if names.empty?
      return if names.any? { |name| name.include?(",") } # filter_by_project splits on commas, so Hackatime can't be asked

      windows = HackatimeDayWindow.where(user_id: ship.user_id, local_date: ship.window_start_date..ship.window_end_date, hackatime_uid: connection.hackatime_uid.to_s)
      from = windows.minimum(:starts_at)
      to = windows.maximum(:ends_at)
      return if from.nil? || to.nil?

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
      ship.update_columns(ai_coding_seconds: ai, art_seconds: art, lapse_seconds: (lapse if art))
    rescue Hackatime::Client::Error
      nil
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
        ship.errors.add(:reviewer_ai_hours, "Hackatime has #{Limits.format(ship.ai_coding_seconds.to_i)} hrs of AI coding, so it can't be less")
      elsif hours > top
        ship.errors.add(:reviewer_ai_hours, "Only #{Limits.format(ship.coded_seconds)} hrs were coded, so AI coding can't be more")
      end
      ship.errors.add(:reviewer_ai_reason, "Say what looked AI-generated") if why.empty?
      ship.errors.add(:reviewer_ai_reason, "Up to #{Ship::REASON_MAX} characters") if why.length > Ship::REASON_MAX
      return false if ship.errors.any?

      ship.update!(reviewer_ai_hours: hours.round(2), reviewer_ai_reason: why)
      true
    end
  end
end
