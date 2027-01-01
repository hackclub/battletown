module Notifications
  # Periodic scan (`bin/rails notifications:ship_reminders`, every 15 minutes or so) that queues the ship nudges.
  #
  # For each live project with a linked Hackatime project, belonging to an onboarded user with a Slack id, it reads the
  # hours coded since the project's last counted ship (`Ships::Window`) and finds the highest threshold in
  # `ships.reminder_hours` (config/game.yml) that the hours have reached: the first is a `ship_reminder`, the second a
  # `ship_mvp`. Only that one is queued, so someone who was away and crossed both gets one message, not two (a pending
  # lower one is cancelled). One message per project per threshold per ship window: the idempotency key is
  # `<kind>:<project id>:<window start>:<threshold hours>`, where the window start is the day after the previous counted
  # ship's last day (`first` when there is none). A new ship starts a new window, so the next one can nudge again.
  #
  # Per-person switches and "no Slack id" are handled by Outbox (a null result, never an error); quiet hours by the
  # dispatcher. Safe to run any number of times, and a failure on one project never stops the others.
  # The first threshold (the ship reminder) is the dashboard's own ship mark, Dashboard::NextStep::LONG_WINDOW (4h 30m), not game.yml's `reminder_hours` first number,
  # so this scan and the dashboard cannot disagree (the DM ladder, Dms::Pacing::ShipLadder, reads the same decision). The second (the MVP nudge) keeps game.yml's.
  # The idempotency key still carries game.yml's own hours (see `key_hours`), so a reminder already queued under the old threshold is not queued a second time.
  module ShipReminders
    KINDS = %w[ship_reminder ship_mvp].freeze # in threshold order

    Result = Data.define(:scanned, :queued)

    module_function

    def thresholds = [ Dashboard::NextStep::LONG_WINDOW.to_i, Ships::Config.current.reminder_seconds.last ]

    # The hours that go into a reminder's idempotency key: game.yml's, as before the first threshold followed the dashboard.
    def key_hours(kind) = Ships::Config.current.reminder_seconds.fetch(KINDS.index(kind.to_s))

    # The seconds of coded time at which `kind` fires.
    def threshold_seconds(kind) = thresholds.fetch(KINDS.index(kind.to_s))

    # While the "ship_reminder_dm" engine message is enabled (Dms::CommitShipReminder), it says the same thing from the dashboard's own decision, so this
    # hours-based scan sends nothing: turning the new message on retires this one without deleting it, and nobody gets both.
    def scan(now: Time.current)
      return Result.new(scanned: 0, queued: 0) if Dms::CommitShipReminder.replaces_old_ship_reminder?

      scanned = 0
      queued = 0
      HackatimeNameFloor.reading_flag_once do # one Flipper read for the whole scan, not one per window
        candidates.find_each do |project|
          scanned += 1
          queued += 1 if check(project, now)
        rescue StandardError => e
          Rails.logger.warn("notifications.ship_reminders error=#{e.class.name}")
        end
      end
      Rails.logger.info("notifications.ship_reminders scanned=#{scanned} queued=#{queued}")
      Result.new(scanned: scanned, queued: queued)
    end

    # Owners are preloaded per batch: Ships::Window and Outbox read the user for every project. (Window reads the links
    # in name order with its own query, so preloading them would not save one.)
    def candidates
      Project.joins(:user).merge(User.where.not(onboarded_at: nil).where.not(slack_id: [ nil, "" ]))
             .where(id: HackatimeLink.real.select(:project_id)).includes(:user) # the staff simulation's made-up link is not a real one
    end

    # Queues the reminder for the highest threshold the project's window has reached. True when a new row was made. A staff member's
    # simulated time (StaffSimulation) never counts toward a threshold (the window is read without it), and nothing at all is queued for a
    # staff member while it is on their account, so neither a reminder nor its once-per-window key is spent on time that was never coded.
    def check(project, now)
      return false if Ships::Deadline.closed_for?(project, now: now)
      return false if project.user.admin? && StaffSimulation.active?(project.user)

      coded = Ships::Window.call(project, simulated: false).seconds
      index = thresholds.rindex { |seconds| coded >= seconds }
      return false unless index

      kind = KINDS.fetch(index)
      lower = KINDS.first(index)
      row = Outbox.enqueue(user: project.user, kind: kind, subject_id: project.id, key: key(project, kind, key_hours(kind)), now: now)
      return false unless row

      cancel_lower(project, lower, now)
      row.previously_new_record?
    end

    def key(project, kind, threshold)
      last_end = project.ships.window_taken.maximum(:window_end_date)
      start = last_end ? (last_end + 1).iso8601 : "first"
      # Ships that end on the same date (the second took only time coded after the first was sent) get their own key, so their reminders are not held back.
      same_day = last_end ? project.ships.window_taken.where(window_end_date: last_end).count : 0
      start = "#{start}-#{same_day}" if same_day > 1
      "#{kind}:#{project.id}:#{start}:#{Message.hours_text(threshold)}"
    end

    def cancel_lower(project, kinds, now)
      return if kinds.empty?

      Notification.pending.where(user_id: project.user_id, subject_id: project.id, kind: kinds).update_all(status: "cancelled", updated_at: now)
    end

    # A submitted ship ends the nudging for its project: pending reminders are no longer true.
    def cancel_pending_for(project_id, now: Time.current)
      Notification.pending.where(kind: KINDS, subject_id: project_id).update_all(status: "cancelled", updated_at: now)
    end
  end
end
