module Notifications
  module Slack
    # Interface. Implementations return a Result and must not raise for delivery problems.
    class Adapter
      # `blocks` is an optional Block Kit array (engine DMs); `text` is always sent too, as the notification and fallback text.
      def deliver_dm(slack_id:, text:, blocks: nil)
        raise NotImplementedError, "#{self.class} must implement deliver_dm"
      end

      # Replaces the text and blocks of a message the bot posted (chat.update), for example after a button was pressed.
      def update_message(channel:, ts:, text:, blocks: nil)
        raise NotImplementedError, "#{self.class} must implement update_message"
      end

      # Whether this adapter really reaches people. The dispatcher refuses to run in production with an adapter that
      # does not, and anywhere else records what it handled as skipped, so a missing token never marks a row sent.
      def delivers? = false
    end
  end
end
