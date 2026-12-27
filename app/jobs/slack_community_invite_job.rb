# Adds one player to the #battletown community channel (Slack conversations.invite, through the one Slack client,
# Notifications::Slack::WebApiAdapter). Queued at sign-in when the person's Slack id is new or changed, and by
# `rake slack:invite_all_to_community` for everyone already signed up. Production runs Active Job on the in-process :async adapter,
# so a job lost to a restart is simply asked for again by the backfill task.
#
# It never raises and never blocks a sign-in. `already_in_channel` counts as success. A retryable Slack answer (rate limit, network)
# puts the job back, at most MAX_ATTEMPTS times; anything else (not_in_channel, missing_scope, channel_not_found ...) is logged as
# one line, with the short error code and no token or Slack id, and dropped. With no SLACK_BOT_TOKEN it does nothing.
class SlackCommunityInviteJob < ApplicationJob
  queue_as :default

  DEFAULT_CHANNEL_ID = "C0CP00VR60Y".freeze
  MAX_ATTEMPTS = 4

  def self.channel_id = ENV["SLACK_COMMUNITY_CHANNEL_ID"].presence || DEFAULT_CHANNEL_ID

  # Cheap and safe to call anywhere: queues nothing without a Slack id or a bot token, and never raises.
  def self.enqueue_for(user)
    return unless user&.slack_id.present? && ENV["SLACK_BOT_TOKEN"].present?

    ActiveRecord.after_all_transactions_commit { perform_later(user.id) }
    nil
  rescue StandardError => error
    Rails.logger.warn("SlackCommunityInviteJob: could not queue (#{error.class})")
    nil
  end

  def perform(user_id, attempt = 1)
    return if ENV["SLACK_BOT_TOKEN"].blank?

    user = User.find_by(id: user_id)
    return unless user&.slack_id.present?

    result = Notifications::Slack::WebApiAdapter.new.invite_to_channel(slack_id: user.slack_id, channel: self.class.channel_id)
    return if result.ok?

    if result.retryable && attempt < MAX_ATTEMPTS
      self.class.set(wait: (result.retry_after || 30).seconds).perform_later(user.id, attempt + 1)
    else
      Rails.logger.warn("SlackCommunityInviteJob: invite failed (#{result.error_code}) for user #{user.id}")
    end
  rescue StandardError => error
    Rails.logger.warn("SlackCommunityInviteJob failed (#{error.class})")
  end
end
