module Dms
  module Pacing
    # The living message (section 2.7): at most one DM in the thread has live buttons. Edits are free (Slack does not buzz on `chat.update`), so a card that is
    # still the same need gets more true by being edited, a card whose need was met is turned into a one-line result, and a card a newer message replaces is
    # stripped of its buttons. Old cards are edited, never deleted, so the thread reads as a calm log. A stale button (a "Commit" after the commit) is the worst
    # failure, so reconciling the cards is part of every run of the decider.
    #
    # Nothing here calls Slack unless messages really go out (NOTIFICATIONS_ENABLED on a delivering adapter): the same switch as the dispatcher. A card is only
    # marked retired when Slack took the edit, so a failed edit is tried again next run. The intro keeps its Unsubscribe button for good (it is the one opt-out
    # button), so it is never a live card.
    module Living
      SUPERSEDED = "Superseded by the message below.".freeze

      module_function

      def deliverable? = Notifications::Dispatcher.enabled? && Notifications::Slack.adapter.delivers?

      # The cards of one player that still have live buttons, newest first.
      def live_cards(user, now:, config: Config.current)
        DmSend.includes(:dm_message).joins(:dm_message)
              .where(user_id: user.id, status: "sent", test: false, retired_at: nil, host_send_id: nil)
              .where.not(slack_ts: [ nil, "" ]).where.not(dm_messages: { key: Dms::Intro::KEY })
              .where("dm_sends.sent_at > ?", now - config.live_card_keep).order(sent_at: :desc, id: :desc).to_a
      end

      # Every run of the decider: cards whose need is met become a one-line result; the commit card is edited when it has grown.
      def reconcile(state)
        return unless deliverable?

        live_cards(state.user, now: state.now, config: state.config).each do |card|
          next if skip_check?(card)

          verdict = Recheck.verdict(card, state)
          if verdict.true_now
            refresh(card, state)
          else
            retire(card, text: verdict.note, now: state.now)
          end
        end
      end

      # A delight card has nothing to resolve (it is a result in itself).
      def skip_check?(card) = card.dm_message.lane == "delight"

      # A newer message went out: every other live card loses its buttons. A delight keeps its words; the rest become one line.
      def supersede(user, except:, now: Time.current)
        return unless deliverable?

        live_cards(user, now: now).each do |card|
          next if card.id == except.id

          card.dm_message.lane == "delight" ? retire(card, text: nil, now: now) : retire(card, text: SUPERSEDED, now: now)
        end
      end

      # Same need, more true: the commit card says the new amount, at most every `edit_throttle`.
      def refresh(card, state)
        return refresh_ship(card, state) if ShipLadder::KEYS.value?(card.dm_message.key)
        return unless card.dm_message.key == Dms::CommitShipReminder::COMMIT_KEY

        project = state.project
        result = state.next_step
        return unless project && result.certain?

        fresh = Dms::CommitShipReminder.vars(state.user, project, result).deep_stringify_keys
        return if fresh["uncommitted_text"] == card.vars["uncommitted_text"]
        return if card.last_edited_at && state.now - card.last_edited_at < state.config.edit_throttle

        card.update!(vars: card.vars.merge(fresh), last_edited_at: state.now)
        content = Content.for_send(card)
        edit(card, text: content.text, blocks: content.blocks) if content
      end

      # A ship card says the clock and what is left: on every run it is edited with the true numbers (no buzz), at most every `edit_throttle`. This is what a return
      # does instead of a new message while the card is live.
      def refresh_ship(card, state)
        return unless state.project && state.next_step.certain?
        return if card.last_edited_at && state.now - card.last_edited_at < state.config.edit_throttle

        fresh = ShipLadder.refresh_vars(state, card.vars["step"].to_i).deep_stringify_keys.slice("ready_text", "left_text", "coins_text", "window_text", "line_passed")
        return if fresh.all? { |key, value| card.vars[key] == value }

        card.update!(vars: card.vars.merge(fresh), last_edited_at: state.now)
        content = Content.for_send(card)
        edit(card, text: content.text, blocks: content.blocks) if content
      end

      # Replaces the card's words with `text` and removes its buttons and picture. With no text the card keeps its own words and look (Content#still: a
      # card made of pasted Block Kit stays that Block Kit), only without anything to press.
      def retire(card, text:, now:)
        if text
          words = text
          blocks = [ { type: "section", text: { type: "mrkdwn", text: text } } ]
        else
          content = Content.for_send(card)
          return unless content

          words = content.text
          blocks = content.still
        end

        result = edit(card, text: words, blocks: blocks)
        card.update!(retired_at: now) if result&.ok?
        result
      end

      def edit(card, text:, blocks:)
        return nil if card.slack_channel.blank? || card.slack_ts.blank?

        result = Notifications::Slack.adapter.update_message(channel: card.slack_channel, ts: card.slack_ts, text: text, blocks: blocks)
        Rails.logger.warn("dms.living update_failed code=#{result.error_code}") unless result.ok?
        result
      end
    end
  end
end
