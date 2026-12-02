module Nps
  # The Slack DM side of the survey that is not the scan itself: when a queued DM should go out, and what to record once one really did.
  module Dm
    module_function

    # When a DM queued now is due: the person's next daily-reminder slot (their own coding days and time), else the next
    # `nps.dm_default_local_time` in their time zone, and never more than `nps.dm_max_wait_hours` from now. The dispatcher still applies
    # quiet hours (22:00 to 07:00 local) and its one-message-per-person-per-run rule.
    def due_at(user, now:, config: Config.current)
      slot = Notifications::Reminders.due_at(user, after: now) || default_slot(user, now, config)
      [ slot, now + config.dm_max_wait ].min
    end

    # The next local `dm_default_local_time` strictly after `now`.
    def default_slot(user, now, config)
      zone = Hours::Days.zone(user.time_zone)
      hour, minute = config.dm_default_local_time.split(":").map(&:to_i)
      date = now.in_time_zone(zone).to_date
      slot = Notifications::Reminders.instant_for(zone, date, hour, minute)
      slot > now ? slot : Notifications::Reminders.instant_for(zone, date + 1, hour, minute)
    end

    # Called by the dispatcher after Slack said ok (a row that was skipped, failed or cancelled never calls it, and a row is sent at
    # most once, so a retry cannot count twice): the DM restarts the "ignored DM" clock and adds to the unanswered count.
    def sent!(user, row, now: Time.current)
      state = NpsState.for_user(user)
      nth = Cadence.ignored_in_a_row(state) + 1
      NpsState.where(id: state.id).update_all([ "last_dm_sent_at = ?, dms_unanswered_in_a_row = dms_unanswered_in_a_row + 1, updated_at = ?", now, now ])
      window = Eligibility.window_date(row.subject_id)
      Analytics::Product.nps_prompt_shown(user, channel: "slack_dm", window_date: window, nth: nth) if window
    end
  end
end
