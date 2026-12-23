module Notifications
  # Keeps exactly one pending daily reminder per eligible user in the outbox.
  #
  # Call `Notifications::Scheduler.schedule_next(user)` when onboarding finishes and whenever the user changes their
  # coding days, coding time, time zone or Slack id. It is idempotent: calling it twice (or concurrently) never makes
  # a second row. If the user is no longer eligible (not onboarded, no Slack id, no schedule, or the daily reminder
  # switched off in their preferences) pending rows are cancelled. The dispatcher calls it after each send to queue the following day.
  #
  # One reminder per local day: once a day's reminder has been sent, a schedule changed later that day (a later time in
  # Settings, say, or a change made while that reminder was in flight) queues the next day's, never a second one today.
  module Scheduler
    KIND = "daily_reminder"

    module_function

    # What controllers call after a schedule, time zone, Slack id or onboarding change: the same as schedule_next, but
    # a failure is logged (class name only) and swallowed, so a problem here can never break the request.
    def refresh(user)
      schedule_next(user)
    rescue StandardError => e
      Rails.logger.warn("notifications.schedule_failed error=#{e.class.name}")
      nil
    end

    # Returns the pending Notification, or nil when the user is not eligible for reminders.
    def schedule_next(user, now: Time.current)
      scheduled_for = next_instant(user, now)
      cancel_other_pending(user, keep: scheduled_for, now: now)
      return nil unless scheduled_for

      enqueue(user, scheduled_for)
    end

    def next_instant(user, now)
      return nil unless user.onboarded? && user.slack_id.present? && Preferences.enabled?(user, KIND)

      Reminders.due_at(user, after: [ now, last_sent_day_end(user, now) ].compact.max)
    end

    # The last instant of the local day whose reminder was sent most recently, or nil. The day is the local date of the
    # sent row's scheduled_for in the user's zone, so a reminder held back by quiet hours past midnight still belongs to the
    # day it was for (and the next day's is not skipped). A row older than two days cannot reach past `now`, so only newer ones are read.
    def last_sent_day_end(user, now)
      zone = Reminders.lookup_zone(user.time_zone)
      last = Notification.where(user_id: user.id, kind: KIND, status: "sent", scheduled_for: (now - 2.days)..).maximum(:scheduled_for)
      return nil unless zone && last

      Reminders.instant_for(zone, last.in_time_zone(zone).to_date + 1, 0, 0) - 1
    end

    def cancel_other_pending(user, keep:, now:)
      scope = Notification.pending.where(user_id: user.id, kind: KIND)
      scope = scope.where.not(scheduled_for: keep) if keep
      scope.update_all(status: "cancelled", updated_at: now)
    end

    def enqueue(user, scheduled_for)
      key = Notification.idempotency_key_for(kind: KIND, user_id: user.id, scheduled_for: scheduled_for)
      row = Notification.find_by(idempotency_key: key) || create_or_find(user, scheduled_for, key)
      revive(row, scheduled_for)
    end

    # The unique indexes (idempotency key, one pending per user and kind) decide any race: the loser re-reads.
    def create_or_find(user, scheduled_for, key)
      Notification.transaction(requires_new: true) do
        Notification.create!(user: user, kind: KIND, channel: "slack_dm", status: "pending",
                             scheduled_for: scheduled_for, due_at: scheduled_for, idempotency_key: key)
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      Notification.find_by(idempotency_key: key) || Notification.pending.find_by(user_id: user.id, kind: KIND)
    end

    # A schedule flipped A -> B -> A cancelled the A row; bring it back instead of colliding with its key.
    # Rows already sent or failed are left alone: that reminder was handled, never send it twice.
    def revive(row, scheduled_for)
      return row unless row&.cancelled? && row.scheduled_for == scheduled_for

      Notification.where(id: row.id, status: "cancelled")
                  .update_all(status: "pending", attempts: 0, last_error_code: nil, due_at: scheduled_for,
                              updated_at: Time.current)
      row.reload
    rescue ActiveRecord::RecordNotUnique
      row.reload
    end
  end
end
