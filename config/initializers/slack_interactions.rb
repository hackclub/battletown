# Slack button handlers register here, by action_id prefix (see SlackInteractions). None yet: the DM engine registers "dm".
#   SlackInteractions.register("dm", Dm::ButtonHandler)
Rails.application.config.to_prepare do
  SlackInteractions.reset! # code reloading in development re-runs this; handlers are classes that reload too
end
