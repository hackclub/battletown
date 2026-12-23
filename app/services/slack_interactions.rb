# One-tap Slack buttons: the receiving side. Slack POSTs a signed form to /slack/interactions (SlackInteractionsController) when someone
# presses a Block Kit button in a message the bot sent. The controller checks the signature, turns each button press in the payload into a
# SlackInteractions::Action, and queues SlackInteractionJob, which hands the action to the handler registered for its prefix.
#
# An action_id looks like "<prefix>:<rest>", for example "dm:daily_reminder:snooze". The prefix (everything before the first colon) picks the
# handler; the handler sees the whole action_id. Register a handler once, at boot (config/initializers/slack_interactions.rb):
#
#   SlackInteractions.register("dm", Dm::ButtonHandler)
#
# A handler is any object that answers `call(action)` (a class with `self.call`, or a lambda). `action` is a SlackInteractions::Action:
# slack_user_id (who pressed it), action_id, value (the button's value, parsed from JSON when it is JSON), response_url, channel and
# message_ts. It runs in a background job (the in-process :async adapter in production), never inside Slack's three second window, and an error
# it raises is logged (class name only) and dropped: a button press is never retried, because pressing it twice must not act twice.
#
# THE HANDLER MUST CHECK WHO PRESSED THE BUTTON. A DM's buttons are for one person, but anyone who can see the message (a forwarded copy, a
# channel it was reposted to) can press them. Compare the clicker with the person the button was made for before doing anything:
#
#   SlackInteractions.require_clicker!(action, user.slack_id)   # raises SlackInteractions::WrongClicker (the job logs it and drops the press)
#   action.clicked_by?(user.slack_id)                           # the same check as a boolean
#
# To change the message after an action, use Notifications::Slack::WebApiAdapter#update_message(channel:, ts:, text:, blocks:) with
# action.channel and action.message_ts. response_url is kept only when it is an https://hooks.slack.com/ address.
module SlackInteractions
  class WrongClicker < StandardError; end

  # Slack allows 255 characters in an action_id and 2000 in a button value; keep what we read within those bounds.
  MAX_ACTION_ID = 255
  MAX_VALUE = 2000
  ACTION_ID_FORMAT = /\A[A-Za-z0-9_.:-]{1,#{MAX_ACTION_ID}}\z/
  RESPONSE_URL_FORMAT = %r{\Ahttps://hooks\.slack\.com/}

  Action = Data.define(:slack_user_id, :action_id, :value, :response_url, :channel, :message_ts) do
    # The part of the action_id before the first colon: the key of the registered handler.
    def prefix = SlackInteractions.prefix_of(action_id)

    # True when the Slack user who pressed the button is `expected_slack_id` (compared in constant time). Blank never matches.
    def clicked_by?(expected_slack_id)
      SlackInteractions.clicker_matches?(slack_user_id, expected_slack_id)
    end

    # The Battletown user who pressed the button, found by their own Slack id (nil when nobody has that id).
    def user = slack_user_id.present? ? User.find_by(slack_id: slack_user_id) : nil

    # A plain hash of strings for the job queue.
    def to_job_hash
      { "slack_user_id" => slack_user_id, "action_id" => action_id, "value" => raw_value, "response_url" => response_url,
        "channel" => channel, "message_ts" => message_ts }
    end

    def raw_value = value.nil? || value.is_a?(String) ? value : JSON.generate(value)

    def self.from_job_hash(hash)
      hash = hash.to_h.stringify_keys
      new(slack_user_id: hash["slack_user_id"], action_id: hash["action_id"], value: SlackInteractions.parse_value(hash["value"]),
          response_url: hash["response_url"], channel: hash["channel"], message_ts: hash["message_ts"])
    end
  end

  @handlers = {}
  @mutex = Mutex.new

  class << self
    def register(prefix, handler)
      prefix = prefix.to_s
      raise ArgumentError, "prefix must be a non-empty string without a colon" if prefix.empty? || prefix.include?(":")
      raise ArgumentError, "handler must respond to #call" unless handler.respond_to?(:call)

      @mutex.synchronize { @handlers[prefix] = handler }
    end

    def handler_for(action_id)
      @mutex.synchronize { @handlers[prefix_of(action_id)] }
    end

    def registered_prefixes = @mutex.synchronize { @handlers.keys }

    # Forgets every handler. For tests and code reloading (config/initializers/slack_interactions.rb).
    def reset! = @mutex.synchronize { @handlers.clear }

    # A copy of the registry, and a way to put it back: tests register their own handlers and must leave nothing behind.
    def snapshot = @mutex.synchronize { @handlers.dup }
    def restore(snapshot) = @mutex.synchronize { @handlers.replace(snapshot) }

    def prefix_of(action_id) = action_id.to_s.split(":", 2).first.to_s

    def clicker_matches?(clicker, expected)
      return false if clicker.blank? || expected.blank?

      ActiveSupport::SecurityUtils.secure_compare(clicker.to_s, expected.to_s)
    end

    def require_clicker!(action, expected_slack_id)
      raise WrongClicker, "the button was pressed by someone it was not made for" unless action.clicked_by?(expected_slack_id)

      true
    end

    # A button's value is a string; a JSON object or array in it is parsed, anything else stays a string.
    def parse_value(raw)
      return raw unless raw.is_a?(String) && raw.start_with?("{", "[")

      JSON.parse(raw)
    rescue JSON::ParserError
      raw
    end

    # Every button press in a block_actions payload as an Action. Anything malformed is skipped, never raised.
    def actions_from(payload)
      user_id = payload.dig("user", "id")
      channel = payload.dig("channel", "id") || payload.dig("container", "channel_id")
      message_ts = payload.dig("message", "ts") || payload.dig("container", "message_ts")
      response_url = payload["response_url"]
      response_url = nil unless response_url.is_a?(String) && RESPONSE_URL_FORMAT.match?(response_url)

      Array(payload["actions"]).filter_map do |entry|
        next unless entry.is_a?(Hash)

        action_id = entry["action_id"]
        next unless action_id.is_a?(String) && ACTION_ID_FORMAT.match?(action_id)

        raw = entry["value"]
        raw = entry.dig("selected_option", "value") if raw.nil?
        raw = nil unless raw.is_a?(String) && raw.length <= MAX_VALUE
        Action.new(slack_user_id: user_id.is_a?(String) ? user_id : nil, action_id: action_id, value: parse_value(raw),
                   response_url: response_url, channel: channel.is_a?(String) ? channel : nil,
                   message_ts: message_ts.is_a?(String) ? message_ts : nil)
      end
    end
  end
end
