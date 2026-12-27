module Dms
  module Pacing
    # The ceiling on every message that is NOT a ship-ladder step (config/dm_pacing.yml `other_per_day`, 1), per person per local day, across BOTH systems: the
    # engine's DMs (dm_sends: queued or sent, or held out of the comparison group when `held_out` is asked for) and the old notification kinds (the daily reminder and
    # the other nudges, sent). Ship-ladder messages neither count nor are held by it: they have their own limit (ShipLadder, `ship_per_day`). The intro is outside it
    # too. Results the player caused never count and are never blocked: a ship approved, changes needed or rejected, a team join request, an order update
    # (TRANSACTIONAL). A delight folded into another message is one message, not two.
    module DailyCap
      TRANSACTIONAL = %w[ship_approved ship_rejected ship_changes_needed crew_join_request order_shipped order_fulfilled order_cancelled order_refunded].freeze
      # The old kinds the cap counts and may hold back: everything on Slack that is neither an engine DM (counted from dm_sends) nor transactional.
      CAPPED_OLD_KINDS = (Notification::ACTIVE_KINDS - TRANSACTIONAL - Notification::ENGINE_KINDS).freeze

      module_function

      # The local day of `now` for the player, as a range of instants.
      def day(user, now)
        start = now.in_time_zone(Hours::Days.zone(user.time_zone)).beginning_of_day
        start...(start + 1.day)
      end

      # The messages the cap does not count: the ship ladder's steps and the intro.
      def exempt_message_ids = DmMessage.where(key: Dms::Pacing::ShipLadder::KEYS.values + [ Dms::Intro::KEY ]).select(:id)

      # Messages this person got (or is about to get) today, from both systems.
      def count(user, now:, held_out: true)
        window = day(user, now)
        statuses = held_out ? DmSend::COUNTED_STATUSES : %w[queued sent]
        engine = DmSend.where(user_id: user.id, test: false, status: statuses, host_send_id: nil).where.not(dm_message_id: exempt_message_ids)
                       .where("#{DmSend::STAMP} >= ? AND #{DmSend::STAMP} < ?", window.begin, window.end).count
        old = Notification.where(user_id: user.id, channel: Notifications::Preferences::SLACK, kind: CAPPED_OLD_KINDS, status: "sent", sent_at: window).count
        engine + old
      end

      def reached?(user, now:, config: Config.current, held_out: true) = count(user, now: now, held_out: held_out) >= config.other_per_day

      # Send time, for a queued engine DM about to go: would sending it break the cap? Counts what has actually been SENT today from both systems (the engine's sent
      # DMs and the old kinds), leaving out the DM itself. A run of the decider can take minutes, so a message it queues may follow one the other system sent after the
      # decider looked. Messages merely queued do not count here, or two queued DMs would cancel each other; each is checked on its own turn. Never true for a
      # ship-ladder step, the intro or a transactional message.
      def breaks_at_send?(send, now:, config: Config.current)
        key = send.dm_message.key
        return false if exempt_message_ids.exists?(id: send.dm_message_id) || TRANSACTIONAL.include?(key)

        user = send.user
        window = day(user, now)
        engine = DmSend.where(user_id: user.id, test: false, status: "sent", host_send_id: nil).where.not(id: send.id).where.not(dm_message_id: exempt_message_ids)
                       .where("#{DmSend::STAMP} >= ? AND #{DmSend::STAMP} < ?", window.begin, window.end).count
        old = Notification.where(user_id: user.id, channel: Notifications::Preferences::SLACK, kind: CAPPED_OLD_KINDS, status: "sent", sent_at: window).count
        engine + old >= config.other_per_day
      end

      # An engine DM was queued or sent to this person today: the old daily reminder is redundant with it and does not go.
      def engine_dm_today?(user, now)
        window = day(user, now)
        DmSend.where(user_id: user.id, test: false, status: %w[queued sent], host_send_id: nil).where("#{DmSend::STAMP} >= ? AND #{DmSend::STAMP} < ?", window.begin, window.end).exists?
      end
    end
  end
end
