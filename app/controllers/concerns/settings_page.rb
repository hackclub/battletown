# What the Settings page and the Settings pop-up share (SettingsController, Settings::NotificationsController and
# HackatimeConnectionsController#destroy). The pop-up on the dashboard and the Armoury is a native <dialog> holding one Turbo Frame "settings"
# (layouts/_account_menu renders it); the gear menu's Settings link loads GET /settings into it. The same page is still a plain page for
# everyone else (emails, the Hackatime sign-in return, the footer link, no JavaScript): the two show the same sections.
#
# A request that comes from inside the pop-up carries the frame's id in its Turbo-Frame header ("settings" for the whole pop-up, "settings_notifications"
# and so on for one section's form). It is answered with the frame's content and no layout, a save renders the section again with a "Saved" line
# (the pop-up stays open; the flash is not used, so it does not turn up on the next full page), and anything else keeps its redirect and its flash.
module SettingsPage
  extend ActiveSupport::Concern

  FRAME_ID = "settings".freeze

  included do
    helper_method :settings_frame?
  end

  private

  # The request is one of the pop-up's own frames, not a plain page.
  def settings_frame?
    turbo_frame_request_id.to_s == FRAME_ID || turbo_frame_request_id.to_s.start_with?("#{FRAME_ID}_")
  end

  # Re-draws the pop-up's content with the section `saved` marked "Saved" (or `message` under it).
  def render_settings_frame(saved:, message: nil, status: :ok)
    @saved = saved
    @saved_message = message
    current_user.reload_hackatime_connection # a disconnect has just deleted the row the user still remembers
    load_page
    render "settings/show", status: status
  end

  def load_page
    @connection = current_user.hackatime_connection
    @settings = Notifications::Preferences.visible_settings(current_user)
    @config = Notifications::Config.current
    load_email_settings
  end

  def load_email_settings
    return unless feature?(:email)

    @email_settings = Notifications::Preferences.visible_settings(current_user, channel: Notifications::Preferences::EMAIL)
    @email_config = Notifications::Email::Config.current
    @email_on = !current_user.email_opted_out?
    @email_address_ok = Notifications::Email.valid_address?(current_user.email)
  end
end
