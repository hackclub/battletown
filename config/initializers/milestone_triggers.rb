# Subscribes Terra's milestone bonus (app/services/ysws_import/milestone/triggers.rb) to the ship approval event. Runs once at boot, after the app is loaded; the
# subscriber block resolves the handler when an event fires, so code reloading keeps working and nothing is subscribed twice. The handler checks the `terra_bonus`
# flag every time: while it is off it does nothing at all.
Rails.application.config.after_initialize do
  YswsImport::Milestone::Triggers.subscribe!
end
