module Dms
  # The triggers the code knows, for the "when does it go out" choice on the admin message form (a message row only holds the name). A later change that
  # starts offering a message from somewhere new adds a line here.
  module Triggers
    ALL = {
      "event:onboarding_completed" => "Someone finishes sign-up (or their Slack id first appears)",
      "after_sync" => "After a Hackatime sync, when the player's numbers change",
      "event:day_goal_reached" => "A player's day crosses the daily goal",
      "event:ship_approved" => "One of a player's ships is approved",
      "scheduled" => "At a set time of day"
    }.freeze

    module_function

    def names = ALL.keys

    SHORT = {
      "event:onboarding_completed" => "Sign-up",
      "after_sync" => "After Hackatime sync",
      "event:day_goal_reached" => "Daily goal reached",
      "event:ship_approved" => "Ship approved",
      "scheduled" => "Scheduled"
    }.freeze

    def label(name) = ALL.fetch(name.to_s, name.to_s)

    # The short name for a table cell.
    def short(name) = SHORT.fetch(name.to_s, name.to_s)

    # [label, value] pairs for a select; keeps a trigger the message already has even if it is not on the list.
    def options(current = nil)
      list = ALL.map { |name, label| [ label, name ] }
      list << [ current, current ] if current.present? && ALL.exclude?(current)
      list
    end
  end
end
