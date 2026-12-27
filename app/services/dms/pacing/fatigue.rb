module Dms
  module Pacing
    # How tired a player is of us, from what they did with the comfort messages they were sent (section 5.1). Worked out from history each time, never stored,
    # so it cannot go stale:
    #
    #   normal         the default
    #   quiet          the last 5 comfort messages were ignored in a row, or 7 of the last 10
    #   critical_only  the player chose "Only coin and streak alerts" (users.dm_critical_only_at), or 8 more were ignored after Quiet began
    #
    # A message is ignored when its time to be noticed ran out (config ignore_after_hours: 2 hours for a commit message, a day for the link question ...) and the
    # player neither tapped it, answered it nor did the thing it asked. One that is acted on sends the player back to normal at once. The intro and the delight
    # messages (cheer, milestones) are never counted, and nor is anything held out (the player never saw it).
    module Fatigue
      module_function

      def level(user, now:, config: Config.current)
        return :critical_only if user.dm_critical_only_at

        outcomes = comfort_outcomes(user, now: now, config: config)
        return :normal if outcomes.empty? || outcomes.first == :acted

        in_row = outcomes.take_while { |outcome| outcome == :ignored }.size
        return :critical_only if in_row >= config.quiet_after_in_row + config.critical_only_after_more
        return :quiet if in_row >= config.quiet_after_in_row

        last_ten = outcomes.first(10)
        last_ten.size == 10 && last_ten.count(:ignored) >= config.quiet_after_of_ten ? :quiet : :normal
      end

      # Newest first: :acted or :ignored for each settled comfort message (one still inside its time to be noticed is left out).
      def comfort_outcomes(user, now:, config: Config.current)
        rows = DmSend.joins(:dm_message).includes(:dm_message)
                     .where(user_id: user.id, status: "sent", test: false, host_send_id: nil, dm_messages: { lane: "comfort" })
                     .order(Arel.sql("#{DmSend::STAMP} DESC")).limit(30)
        rows.filter_map { |send| outcome(send, now: now, config: config) }
      end

      def outcome(send, now:, config: Config.current)
        return :acted if responded?(send)

        (send.sent_at || send.created_at) <= now - config.ignore_after_for(send.dm_message.key) ? :ignored : nil
      end

      def responded?(send) = send.acted_at.present? || send.clicked_at.present? || send.converted_at.present?

      # The ship ladder's version, newest first: [send, :acted or :ignored] for each settled ship message (one still inside its time to be noticed is left out).
      def ship_outcomes(user, now:, config: Config.current)
        ids = DmMessage.where(key: ShipLadder::KEYS.values).select(:id)
        rows = DmSend.includes(:dm_message).where(user_id: user.id, status: "sent", test: false, host_send_id: nil, dm_message_id: ids)
                     .order(Arel.sql("#{DmSend::STAMP} DESC")).limit(config.ship_backoff_ignored + 3)
        rows.filter_map { |send| (result = outcome(send, now: now, config: config)) && [ send, result ] }
      end

      # The last `ship_backoff_ignored` ship messages were all ignored and the player has not shipped since: they get one ship message a cycle (ShipLadder.block_reason).
      def ship_backed_off?(user, now:, config: Config.current)
        recent = ship_outcomes(user, now: now, config: config).first(config.ship_backoff_ignored)
        return false unless recent.size == config.ship_backoff_ignored && recent.all? { |_, result| result == :ignored }

        oldest = recent.last.first
        !Ship.window_taken.where(user_id: user.id).where("ships.created_at > ?", oldest.sent_at || oldest.created_at).exists?
      end

      # The critical messages' version: the last `count` critical sends settled as ignored (none answered), judged by the same rule.
      def critical_ignored(user, count, now:, config: Config.current)
        rows = DmSend.joins(:dm_message).includes(:dm_message)
                     .where(user_id: user.id, status: "sent", test: false, host_send_id: nil, dm_messages: { lane: "critical" })
                     .order(Arel.sql("#{DmSend::STAMP} DESC")).limit(count).to_a
        rows.size == count && rows.all? { |send| outcome(send, now: now, config: config) == :ignored }
      end
    end
  end
end
