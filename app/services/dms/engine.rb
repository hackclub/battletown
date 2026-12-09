module Dms
  # The one way an engine DM is offered to a person. Every trigger calls `Dms::Engine.offer`; nothing else creates a DmSend.
  #
  #   Dms::Engine.offer(user: user, key: "cheer", subject_key: "day:2026-12-09",
  #                     vars: { name: "Sam" }, buttons_vars: { dashboard_url: "https://..." })
  #
  # `key` names a DmMessage; `subject_key` says what the offer is about (a date, a project id): offering the same subject of the same message to the same
  # person twice does nothing the second time. `vars` fill {placeholders} in the copy; `buttons_vars` are extra values for the button templates (merged
  # over `vars`; both are kept in dm_sends.vars). Returns the DmSend (status "queued", or "held_out" for someone in the holdout), or nil when nothing was
  # offered. A nil is never an error: the reason is logged (`dms.skip key=... reason=...`) and `Engine.check` gives it to a caller that wants it.
  #
  # The "intro" message (Dms::Intro) goes first: while it is enabled, any other message is held back until the person has been sent it.
  #
  # Nothing is offered when: the message is missing or off; the person has no Slack id, is not onboarded, muted engine DMs, is an admin, is outside the
  # message's audience, switched off its `preference_kind`; the subject was offered already; the message's cooldown or max_sends_per_user is not met; or (for a
  # message that counts toward them) a global cap in Dms::Caps is reached. Otherwise the person is assigned (Dms::Assigner): the holdout is recorded and
  # nothing is sent; everyone else gets a queued DmSend and a Notification of kind "dm", and from there the existing Dispatcher takes over: quiet hours,
  # retries, the NOTIFICATIONS_ENABLED switch and the lateness cutoff all apply as for every other message.
  module Engine
    module_function

    def offer(user:, key:, vars:, subject_key:, buttons_vars: {}, now: Time.current)
      message, reason = check(user: user, key: key, subject_key: subject_key, now: now)
      return skipped(key, reason) if reason
      return intro_first(user, key, now) if Intro.pending?(user) && message.key != Intro::KEY

      all_vars = serializable(vars).merge(serializable(buttons_vars))
      assignment = Assigner.assign(user: user, message: message)
      return record(user, message, subject_key, vars: all_vars, holdout: true, status: "held_out") if assignment.holdout?

      variant = assignment.variant
      return skipped(key, :no_variant) unless variant
      return skipped(key, :unrenderable) unless variant.renderable?(all_vars)

      queue(user, message, variant, subject_key, all_vars)
    end

    # The gate: while the intro message is enabled, no other engine DM goes to a person who has not been sent the intro. It is offered now instead (nil when the
    # person cannot get it either) and this DM is skipped as :intro_pending.
    def intro_first(user, key, now)
      Intro.offer(user, now: now)
      skipped(key, :intro_pending)
    end
    private_class_method :intro_first

    # [message, reason]: the reason is nil when `offer` would go ahead with this person and subject (it does not look at variants).
    def check(user:, key:, subject_key:, now: Time.current)
      message = DmMessage.find_by(key: key.to_s)
      return [ nil, :unknown_message ] unless message

      [ message, reason_to_skip(user, message, subject_key.to_s, now) ]
    end

    def reason_to_skip(user, message, subject_key, now)
      return :disabled unless message.enabled?
      return :no_user unless user
      return :no_slack_id if user.slack_id.blank?
      return :not_onboarded unless user.onboarded?
      return :muted if user.dm_muted_at
      return :admin if user.admin?
      return :audience unless Audiences.include?(message.audience, user)
      return :preference_off if message.preference_kind && !Notifications::Preferences.enabled?(user, message.preference_kind)
      return :already_offered if DmSend.exists?(user_id: user.id, dm_message_id: message.id, subject_key: subject_key)

      history = DmSend.counted.where(user_id: user.id, dm_message_id: message.id)
      return :cooldown if message.cooldown_hours.positive? && history.where("#{DmSend::STAMP} > ?", now - message.cooldown_hours.hours).exists?
      return :max_sends if message.max_sends_per_user && history.count >= message.max_sends_per_user

      message.counts_toward_caps ? Caps.blocked_by(user, now: now) : nil
    end
    private_class_method :reason_to_skip

    def queue(user, message, variant, subject_key, vars)
      send = nil
      DmSend.transaction do
        send = DmSend.create!(user: user, dm_message: message, dm_variant: variant, subject_key: subject_key, vars: vars, status: "queued")
        row = Notifications::Outbox.enqueue(user: user, kind: "dm", subject_id: send.id, key: "dm:#{send.id}")
        raise ActiveRecord::Rollback unless row

        send.update!(notification_id: row.id)
      end
      send&.persisted? && send.notification_id ? send : skipped(message.key, :not_eligible)
    rescue ActiveRecord::RecordNotUnique
      skipped(message.key, :already_offered)
    end
    private_class_method :queue

    def record(user, message, subject_key, **attributes)
      DmSend.create!(user: user, dm_message: message, subject_key: subject_key, **attributes)
    rescue ActiveRecord::RecordNotUnique
      skipped(message.key, :already_offered)
    end
    private_class_method :record

    # Always nil. Logs the message key and the reason only: no person, no text.
    def skipped(key, reason)
      Rails.logger.info("dms.skip key=#{key} reason=#{reason}")
      nil
    end
    private_class_method :skipped

    # What goes in the jsonb snapshot: string keys, plain JSON values.
    def serializable(hash) = (hash || {}).to_h.deep_stringify_keys.as_json
    private_class_method :serializable
  end
end
