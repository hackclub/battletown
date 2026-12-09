# POST /slack/interactions: where Slack sends a person's button press (Interactivity request URL in config/slack/manifest.yml).
# No session and no sign-in (it inherits ActionController::API, so there is no CSRF check and no cookie): the credential is Slack's
# request signature, checked against the raw body before anything is parsed. A missing SLACK_SIGNING_SECRET answers 503 (and is logged),
# a bad or stale signature 401. Only `block_actions` payloads do anything; every other type is acknowledged and ignored.
# Each button press is queued (SlackInteractionJob) and the answer is an empty 200, well inside Slack's three second limit.
class SlackInteractionsController < ActionController::API
  def create
    secret = ENV["SLACK_SIGNING_SECRET"].presence
    unless secret
      Rails.logger.error("slack.interactions signing_secret_missing")
      return head :service_unavailable
    end

    body = request.raw_post.to_s # before anything touches params
    signature = SlackInteractions::Signature.new(secret)
    unless signature.valid?(timestamp: request.headers["X-Slack-Request-Timestamp"], signature: request.headers["X-Slack-Signature"], body: body)
      Rails.logger.warn("slack.interactions bad_signature")
      return head :unauthorized
    end

    payload = parse_payload(body)
    return head :bad_request unless payload

    if payload["type"] == "block_actions"
      SlackInteractions.actions_from(payload).each { |action| SlackInteractionJob.perform_later(action.to_job_hash) }
    else
      Rails.logger.info("slack.interactions ignored_type")
    end
    head :ok
  end

  private

  # The form's single `payload` field holds the JSON. Read from the raw body so the signed bytes and the parsed ones are the same.
  def parse_payload(body)
    field = URI.decode_www_form(body).assoc("payload")&.last
    parsed = JSON.parse(field.to_s)
    parsed.is_a?(Hash) ? parsed : nil
  rescue JSON::ParserError, ArgumentError
    nil
  end
end
