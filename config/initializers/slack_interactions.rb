# Slack button handlers register here, by action_id prefix (see SlackInteractions).
#   "dm"  the engine DMs' buttons (Dms::ButtonHandler): the intro's Unsubscribe, the project-link DM's project buttons.
Rails.application.config.to_prepare do
  SlackInteractions.reset! # code reloading in development re-runs this; handlers are classes that reload too
  SlackInteractions.register("dm", Dms::ButtonHandler)
  SlackInteractions.register("notif", Notifications::ButtonHandler)
end
