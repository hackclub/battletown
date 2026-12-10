module Dms
  module Pacing
    # Quiet hours for engine DMs, in the player's own zone: the window from config/notifications.yml (22:00 to 07:00), ending at 08:30 on a Saturday or Sunday
    # morning, plus the night-owl rule (after activity inside the window, nothing until 5 hours later, so a player who stops coding at 02:30 is not woken at 07:00).
    # Nothing is sent in quiet hours and nothing is held and replayed: the decider simply runs again afterwards and works from what is true then. Other
    # notification kinds keep Notifications::QuietHours (their rows are moved to the end of the window).
    module Quiet
      Hold = Data.define(:reason, :until)

      module_function

      # nil when `instant` may be used, else a Hold (:quiet_hours or :night_owl) with the instant it lifts.
      def hold(instant, zone, last_activity_at: nil, config: Config.current)
        ending = window_end(instant, zone, config: config)
        return Hold.new(:quiet_hours, ending) if ending

        return nil unless last_activity_at && last_activity_at <= instant

        activity_end = window_end(last_activity_at, zone, config: config)
        return nil unless activity_end

        lifts = [ activity_end, last_activity_at + config.night_owl ].max
        instant < lifts ? Hold.new(:night_owl, lifts) : nil
      end

      # The instant the quiet window containing `instant` ends, or nil outside it.
      def window_end(instant, zone, config: Config.current)
        notifications = Notifications::Config.current
        start_minute = notifications.quiet_start
        end_minute = notifications.quiet_end
        return Notifications::QuietHours.deferral(instant, zone, config: notifications) if start_minute <= end_minute

        local = instant.in_time_zone(zone)
        minute = local.hour * 60 + local.min
        date = minute >= start_minute ? local.to_date + 1 : local.to_date
        minute_end = date.saturday? || date.sunday? ? [ end_minute, config.weekend_quiet_end ].max : end_minute
        return nil unless minute >= start_minute || minute < minute_end

        Notifications::Reminders.instant_for(zone, date, minute_end / 60, minute_end % 60)
      end

      # Whether `instant` is inside the pre-quiet slot (21:45 up to the start of quiet hours): the last chance to say something before the night.
      def pre_quiet?(instant, zone, config: Config.current)
        local = instant.in_time_zone(zone)
        minute = local.hour * 60 + local.min
        minute >= config.pre_quiet_slot && minute < Notifications::Config.current.quiet_start
      end
    end
  end
end
