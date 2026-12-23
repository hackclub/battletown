module SettingsHelper
  # The data attributes of a Settings form. On the page a save is a normal form post (it redirects back with the flash); inside the pop-up it is
  # left to Turbo, which sends it from within its section's frame and draws that frame again (SettingsPage#render_settings_frame).
  def settings_form_data
    settings_frame? ? {} : { turbo: false }
  end

  # The quiet hours (Notifications::QuietHours, config/notifications.yml) as ["10:00 pm", "7:00 am"], or nil when there are none.
  def quiet_hours_text(config = Notifications::Config.current)
    return if config.quiet_start == config.quiet_end

    [ config.quiet_start, config.quiet_end ].map { |minutes| coding_time_text(format("%02d:%02d", *minutes.divmod(60))) }
  end
end
