# Runs the handler for one Slack button press (see SlackInteractions). Queued by SlackInteractionsController so the HTTP answer to Slack stays
# inside its three second limit. Never retries: a button press is not idempotent, and a handler that fails must not act a second time. An error
# is logged as one line with the exception class and the action prefix only (no Slack id, value or message text).
class SlackInteractionJob < ApplicationJob
  queue_as :default

  def perform(action_hash)
    action = SlackInteractions::Action.from_job_hash(action_hash)
    handler = SlackInteractions.handler_for(action.action_id)
    return Rails.logger.info("slack.interactions unknown_action prefix=#{action.prefix}") unless handler

    begin
      handler.call(action)
    rescue SlackInteractions::WrongClicker
      Rails.logger.warn("slack.interactions wrong_clicker prefix=#{action.prefix}")
    rescue StandardError => error
      Rails.logger.error("slack.interactions handler_failed prefix=#{action.prefix} error=#{error.class}")
    end
  end
end
