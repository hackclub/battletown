module Notifications
  # Periodic scan (`bin/rails notifications:nps_prompts`, a few times a day from cron) that queues the NPS survey DM (kind
  # `nps_prompt`) for people whose survey is due (Nps::Cadence) AND who are NOT on the platform: people who used the site in the last
  # `nps.presence_hours` get Orpheus in the app instead, never both for one due prompt. Behind the Flipper flag `nps`: with the flag
  # off it reads nothing, queues nothing and reports zero.
  #
  # Per person, in this order (the cheap checks first): due? not on the platform? fewer than `nps.max_dms_without_answer` DMs in a row
  # without an answer or dismissal? active enough to message (Nps::Eligibility.dm_check)? Then the row is queued for the person's next
  # reminder slot (Nps::Dm.due_at); the dispatcher re-checks that they are still away when it sends.
  #
  # One message per person per prompt: the idempotency key is `nps_prompt:<user id>:<window date>` (the window is the local date the
  # prompt became due), so a repeated or concurrent scan never queues a second one, and a cancelled or failed row keeps the key used.
  # "No Slack id", "not onboarded" and the person's own switch are handled by Outbox (a nil result); quiet hours and the kill switch
  # by the dispatcher. A failure on one person never stops the others. Only counts are logged.
  module NpsPrompts
    BATCH = 500
    Result = Data.define(:scanned, :queued, :skipped_on_platform, :skipped_cap, :skipped_not_active, :skipped_opted_out) do
      def self.zero = new(scanned: 0, queued: 0, skipped_on_platform: 0, skipped_cap: 0, skipped_not_active: 0, skipped_opted_out: 0)
    end

    module_function

    def scan(now: Time.current, config: Nps::Config.current)
      return Result.zero unless Features.enabled?(:nps)

      counts = Hash.new(0)
      candidates(now, config).find_in_batches(batch_size: BATCH) do |users|
        states = NpsState.where(user_id: users.map(&:id)).index_by(&:user_id)
        users.each do |user|
          counts[:scanned] += 1
          outcome = consider(user, states[user.id], now, config)
          counts[outcome] += 1 if outcome
        rescue StandardError => e
          Rails.logger.warn("notifications.nps_prompts error=#{e.class.name}")
        end
      end
      result = Result.new(**Result.members.index_with { |member| counts[member] })
      Rails.logger.info("notifications.nps_prompts #{result.to_h.map { |key, value| "#{key}=#{value}" }.join(' ')}")
      result
    end

    # Onboarded users with a Slack id who have any ledger row in the window (a wide UTC range: local dates differ from UTC
    # by up to a day either way); Eligibility does the exact, per-time-zone check.
    def candidates(now, config)
      from = now.utc.to_date - config.active_days - 1
      User.where.not(onboarded_at: nil).where.not(slack_id: [ nil, "" ])
          .where(id: HourEntry.where(local_date: from..(now.utc.to_date + 1)).select(:user_id))
    end

    # One of :queued, :skipped_on_platform, :skipped_cap, :skipped_not_active, :skipped_opted_out, or nil (nothing to do: not due, or
    # already queued for this prompt).
    def consider(user, state, now, config)
      verdict = Nps::Cadence.verdict(user, state: state, now: now, config: config)
      return nil unless verdict.due?
      return skip(user, verdict, :on_platform, :skipped_on_platform) if verdict.on_platform
      return skip(user, verdict, :dm_cap, :skipped_cap) if state && state.dms_unanswered_in_a_row >= config.max_dms_without_answer
      return skip(user, verdict, :not_active, :skipped_not_active) unless Nps::Eligibility.dm_reachable?(user, now: now, config: config)

      queue(user, verdict, now, config)
    end

    def skip(user, verdict, reason, outcome)
      Analytics::Product.nps_dm_skipped(user, reason: reason.to_s, window_date: verdict.window_date)
      outcome
    end

    def queue(user, verdict, now, config)
      date = verdict.window_date
      row = Outbox.enqueue(user: user, kind: "nps_prompt", subject_id: Nps::Eligibility.subject_id(date), key: Nps::Eligibility.key(user, date),
                           now: now, due_at: Nps::Dm.due_at(user, now: now, config: config))
      return skip(user, verdict, :opted_out, :skipped_opted_out) if row.nil? && !Preferences.enabled?(user, "nps_prompt")

      :queued if row.present? && row.previously_new_record?
    end
  end
end
