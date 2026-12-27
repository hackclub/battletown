module Dms
  module Pacing
    # Typed view of config/dm_pacing.yml. `Config.current` is memoised; build a variant with `current.with(...)` (the tests do).
    Config = Data.define(:heads_up_seconds, :last_call_min, :last_call_max, :last_call_after_heads_up, :ship_cycle_cap, :snooze, :ship_per_day, :ship_returns_per_cycle, :ship_backoff_ignored, :other_per_day, :commit_with_ship_seconds,
                         :gap, :comfort_gap, :comfort_per_day, :quiet_comfort_per_week, :first_activity, :dashboard_visit, :edit_throttle,
                         :commit_seconds, :commit_seconds_tracked, :link_bump, :link_final, :plugin_bump,
                         :weekend_quiet_end, :night_owl, :pre_quiet_slot, :pre_quiet_min_sessions,
                         :active_seconds, :active_window, :away, :session_gap, :default_session,
                         :streak_min_days, :streak_freeze_min_days, :streak_from_hour, :streak_until_hour, :streak_default_time, :streak_after_mark,
                         :streak_night_owl_share, :streak_last_call_time,
                         :cheer_milestones, :cheer_every, :cheer_comeback_days,
                         :quiet_after_in_row, :quiet_after_of_ten, :critical_only_after_more, :ignore_after, :critical_tired_ignored, :critical_tired_late_ships,
                         :decisions_keep, :live_card_keep) do
      def self.current = @current ||= from_hash(Rails.application.config_for(:dm_pacing))

      def self.reset! = @current = nil

      def self.from_hash(hash)
        h = hash.with_indifferent_access
        new(
          heads_up_seconds: Dashboard::NextStep::LONG_WINDOW.to_i, last_call_min: h.fetch(:last_call_min_minutes).to_i.minutes,
          last_call_max: h.fetch(:last_call_max_minutes).to_i.minutes, last_call_after_heads_up: h.fetch(:last_call_after_heads_up_minutes).to_i.minutes,
          ship_cycle_cap: h.fetch(:ship_cycle_cap).to_i, snooze: h.fetch(:snooze_hours).to_i.hours, ship_per_day: h.fetch(:ship_per_day).to_i,
          ship_returns_per_cycle: h.fetch(:ship_returns_per_cycle).to_i, ship_backoff_ignored: h.fetch(:ship_backoff_ignored).to_i, other_per_day: h.fetch(:other_per_day).to_i,
          commit_with_ship_seconds: h.fetch(:commit_with_ship_minutes).to_i * 60,
          gap: h.fetch(:gap_minutes).to_i.minutes, comfort_gap: h.fetch(:comfort_gap_hours).to_i.hours, comfort_per_day: h.fetch(:comfort_per_day).to_i,
          quiet_comfort_per_week: h.fetch(:quiet_comfort_per_week).to_i, first_activity: h.fetch(:first_activity_minutes).to_i.minutes,
          dashboard_visit: h.fetch(:dashboard_visit_minutes).to_i.minutes, edit_throttle: h.fetch(:edit_throttle_minutes).to_i.minutes,
          commit_seconds: h.fetch(:commit_minutes).to_i * 60, commit_seconds_tracked: h.fetch(:commit_minutes_tracked).to_i * 60,
          link_bump: h.fetch(:link_bump_hours).to_i.hours, link_final: h.fetch(:link_final_days).to_i.days, plugin_bump: h.fetch(:plugin_bump_days).to_i.days,
          weekend_quiet_end: minutes_of_day(h.fetch(:weekend_quiet_end)), night_owl: h.fetch(:night_owl_hours).to_i.hours,
          pre_quiet_slot: minutes_of_day(h.fetch(:pre_quiet_slot)), pre_quiet_min_sessions: h.fetch(:pre_quiet_min_sessions).to_i,
          active_seconds: h.fetch(:active_minutes).to_i * 60, active_window: h.fetch(:active_window_minutes).to_i.minutes, away: h.fetch(:away_hours).to_i.hours,
          session_gap: h.fetch(:session_gap_minutes).to_i.minutes, default_session: h.fetch(:default_session_minutes).to_i.minutes,
          streak_min_days: h.fetch(:streak_min_days).to_i, streak_freeze_min_days: h.fetch(:streak_freeze_min_days).to_i,
          streak_from_hour: h.fetch(:streak_from_hour).to_i, streak_until_hour: h.fetch(:streak_until_hour).to_i,
          streak_default_time: minutes_of_day(h.fetch(:streak_default_time)), streak_after_mark: h.fetch(:streak_after_mark_hours).to_i.hours,
          streak_night_owl_share: h.fetch(:streak_night_owl_share).to_f, streak_last_call_time: minutes_of_day(h.fetch(:streak_last_call_time)),
          cheer_milestones: Array(h.fetch(:cheer_streak_milestones)).map(&:to_i).freeze, cheer_every: h.fetch(:cheer_streak_every).to_i,
          cheer_comeback_days: h.fetch(:cheer_comeback_days).to_i,
          quiet_after_in_row: h.fetch(:quiet_after_ignored_in_row).to_i, quiet_after_of_ten: h.fetch(:quiet_after_ignored_of_ten).to_i,
          critical_only_after_more: h.fetch(:critical_only_after_more_ignored).to_i,
          ignore_after: h.fetch(:ignore_after_hours).to_h.transform_keys(&:to_s).transform_values { |hours| hours.to_i.hours }.freeze,
          critical_tired_ignored: h.fetch(:critical_tired_ignored).to_i, critical_tired_late_ships: h.fetch(:critical_tired_late_ships).to_i,
          decisions_keep: h.fetch(:decisions_keep_days).to_i.days, live_card_keep: h.fetch(:live_card_days).to_i.days
        )
      end

      def self.minutes_of_day(value)
        match = Notifications::Reminders::TIME_FORMAT.match(value.to_s) or raise ArgumentError, "dm_pacing.yml: bad time #{value.inspect}"
        match[1].to_i * 60 + match[2].to_i
      end

      # How long a message of this key is given before it counts as ignored.
      def ignore_after_for(key) = ignore_after.fetch(key.to_s) { ignore_after.fetch("default") }
    end
  end
end
