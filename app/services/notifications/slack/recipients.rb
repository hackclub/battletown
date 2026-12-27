module Notifications
  module Slack
    # Who the real Slack adapter may message. In production: anyone. Everywhere else (development, staging, tests): only the Slack ids in the comma-separated
    # ADMIN_SLACK_IDS environment variable (the staff's own), read at call time. A development machine that has the production bot token in its .env
    # can therefore never message a real player: the adapter refuses before any request is made.
    module Recipients
      ENV_KEY = "ADMIN_SLACK_IDS".freeze

      module_function

      def admin_ids(raw = ENV[ENV_KEY]) = raw.to_s.split(",").map(&:strip).reject(&:empty?).uniq

      def allowed?(slack_id)
        return true if Rails.env.production?

        slack_id.present? && admin_ids.include?(slack_id.to_s)
      end
    end
  end
end
