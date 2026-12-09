module Dms
  # The named groups a DM can be aimed at, defined in code (a message row only holds the name). The engine asks `include?` before it offers, so an audience
  # is a safety check as well as a label. A later change adds an audience by adding a line here, for example
  #   "linked_players" => ->(user) { user.projects.joins(:hackatime_links).exists? }
  module Audiences
    REGISTRY = {
      "everyone" => ->(_user) { true },
      "players" => ->(user) { user.onboarded? }
    }.freeze

    module_function

    def names = REGISTRY.keys

    def include?(name, user)
      scope = REGISTRY[name.to_s]
      !scope.nil? && scope.call(user) ? true : false
    end
  end
end
