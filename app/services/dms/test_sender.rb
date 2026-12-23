module Dms
  # "Send test to me": one variant of a message, filled in with a chosen player's values (or sample ones), sent to the signed-in admin's OWN Slack id and no one
  # else's. The recipient is not a parameter: it is `admin.slack_id`, so no form field or request can aim it elsewhere.
  #
  # It goes round the engine on purpose (the engine skips admins and switched-off messages, and applies caps), but uses the same Dms::Content as a real send, so
  # the test looks exactly like the real thing. It leaves a dm_send with test: true, which no cap, cooldown or statistic ever counts. Outside production the real
  # Slack adapter still refuses any Slack id that is not on ADMIN_SLACK_IDS (Notifications::Slack::Recipients). NOTIFICATIONS_ENABLED is not consulted: a
  # test to yourself goes out whenever a Slack token is present.
  module TestSender
    Result = Struct.new(:ok, :message, keyword_init: true) do
      def ok? = ok == true
    end

    ERRORS = {
      "recipient_not_allowed" => "Slack was not asked: outside production this server only messages the Slack ids in ADMIN_SLACK_IDS, and yours is not one of them.",
      "missing_token" => "There is no Slack token on this server.",
      "user_not_found" => "Slack does not know your Slack id.",
      "channel_not_found" => "Slack cannot open a chat with your Slack id."
    }.freeze
    UNRENDERABLE = "That wording cannot be filled in with these values, so there is nothing to send.".freeze

    module_function

    def call(admin:, variant:, vars:, adapter: Notifications::Slack.adapter)
      return failure("Your account has no Slack id, so there is nowhere to send a test.") if admin.slack_id.blank?
      return failure(UNRENDERABLE) unless variant.renderable?(vars)

      send = DmSend.create!(user: admin, dm_message: variant.dm_message, dm_variant: variant, subject_key: "test:#{SecureRandom.hex(8)}", vars: vars,
                            status: "queued", test: true)
      content = Content.for_send(send)
      return finish(send, "failed", "unrenderable", failure(UNRENDERABLE)) unless content

      result = adapter.deliver_dm(slack_id: admin.slack_id, text: content.text, blocks: content.blocks)
      unless result.ok?
        return finish(send, "failed", code(result.error_code), failure(ERRORS.fetch(result.error_code.to_s, "Slack did not take it (#{code(result.error_code)}).")))
      end
      return finish(send, "skipped", "not_delivered", failure("This server is not connected to Slack (no token), so nothing was sent.")) unless adapter.delivers?

      send.update!(status: "sent", sent_at: Time.current, slack_channel: result.channel, slack_ts: result.ts)
      Result.new(ok: true, message: "Sent the test to your own Slack DM.")
    end

    def finish(send, status, reason, result)
      send.update!(status: status, skip_reason: reason)
      result
    end

    def failure(message) = Result.new(ok: false, message: message)

    def code(value) = value.to_s.match?(/\A[a-z0-9_]{1,40}\z/) ? value.to_s : "unknown_error"
    private_class_method :finish, :failure, :code
  end
end
