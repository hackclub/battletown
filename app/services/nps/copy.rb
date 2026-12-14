module Nps
  # The words of Orpheus (config/nps_copy.yml), read once. Plain text only: the view escapes it, and the controller gets the lines it needs
  # for the bubble as JSON in a data attribute (never HTML).
  module Copy
    # The one question, word for word, on every surface that asks it (the Orpheus bubble and the Slack link page).
    QUESTION = "How likely would you be to recommend Battletown to a friend?".freeze
    LOW = "Not likely".freeze
    HIGH = "Very likely".freeze

    module_function

    def current
      @current ||= JSON.parse(Rails.application.config_for(:nps_copy).to_json).freeze # plain string keys, not the options object's symbols
    end

    def reset!
      @current = nil
    end

    def [](key) = current.fetch(key.to_s)

    # What the Stimulus controller needs to say after the page has loaded.
    def for_script
      current.slice("not_now", "gone", "thanks", "sent", "score", "need_text", "dismiss_failed", "send_failed", "stale")
    end
  end
end
