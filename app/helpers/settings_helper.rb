module SettingsHelper
  # The data attributes of a Settings form. On the page a save is a normal form post (it redirects back with the flash); inside the pop-up it is
  # left to Turbo, which sends it from within its section's frame and draws that frame again (SettingsPage#render_settings_frame).
  def settings_form_data
    settings_frame? ? {} : { turbo: false }
  end
end
