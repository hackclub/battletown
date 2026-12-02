module Nps
  # The words of Orpheus (config/nps_copy.yml), read once. Plain text only: the view escapes it, and the controller gets the lines it needs
  # for the bubble as JSON in a data attribute (never HTML).
  module Copy
    module_function

    def current
      @current ||= JSON.parse(Rails.application.config_for(:nps_copy).to_json).freeze # plain string keys, not the options object's symbols
    end

    def reset!
      @current = nil
    end

    def [](key) = current.fetch(key.to_s)

    # What the Stimulus controller needs to talk: every line that can appear after the page has loaded.
    def for_script
      current.slice("bubble", "plead", "desperate", "not_now", "gone", "thanks", "sent", "score", "dismiss_failed", "send_failed", "stale")
    end
  end
end
