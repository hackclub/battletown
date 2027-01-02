# Outbox row for an outbound notification. Holds no message text and no recipient address (see the migration):
# the text is built from `kind` at send time and the recipient is the user's Slack id at send time.
class Notification < ApplicationRecord
  # daily_reminder is scheduled from the user's coding days (Notifications::Scheduler); the others are about one thing
  # (`subject_id`): link_question a LinkSuggestion, ship_reminder / ship_mvp a Project, ship_approved / ship_rejected / ship_changes_needed a Ship,
  # returning_nudge the day count (since 1970-01-01) of the user's last active day (feature flag `returning`),
  # nps_prompt RETIRED (see RETIRED_KINDS), order_shipped / order_fulfilled /
  # order_cancelled / order_refunded an Order (the order id; never the tracking number), crew_join_request a TeamJoinRequest (flag `team`).
  # `dm` is an engine DM (Dms::Engine): `subject_id` is the DmSend id, the copy and buttons come from the message's variant, not from config/notifications.yml.
  KINDS = %w[daily_reminder link_question ship_reminder ship_mvp ship_approved ship_rejected ship_changes_needed returning_nudge nps_prompt
             order_shipped order_fulfilled order_cancelled order_refunded crew_join_request dm].freeze
  # Kinds that have no Settings switch of their own and no template in notifications.yml (Dms: each message has its own copy, and a person mutes them all).
  ENGINE_KINDS = %w[dm].freeze
  # Results of something the person did themselves (a ship review, an order, a team request). Everything else on Slack is a nudge, so a new kind is one until
  # it is listed here: nudges stop when the person unsubscribes or asks for "Only coin and streak alerts" (Notifications::Preferences) and share the daily cap.
  TRANSACTIONAL_KINDS = %w[ship_approved ship_rejected ship_changes_needed crew_join_request order_shipped order_fulfilled order_cancelled order_refunded].freeze
  # Kinds that are no longer sent. `nps_prompt` was the Slack survey DM (about a survey window: the user's local date as a number), removed 2026-12-02
  # when the survey became in-app only. The value stays in KINDS and in the database constraint because old rows hold it (they are kept);
  # nothing queues it, Settings does not list it, and the dispatcher cancels any that is still pending (cancel code `retired`).
  RETIRED_KINDS = %w[nps_prompt].freeze
  ACTIVE_KINDS = (KINDS - RETIRED_KINDS).freeze
  # The nudges that are not engine DMs: the daily reminder, the ship reminders, the link question and the welcome-back nudge.
  NUDGE_KINDS = (ACTIVE_KINDS - TRANSACTIONAL_KINDS - ENGINE_KINDS).freeze
  EVENT_KINDS = (KINDS - %w[daily_reminder]).freeze
  CHANNELS = %w[slack_dm email].freeze
  # skipped: handled by an adapter that does not really deliver (the log adapter in development, the null adapter in
  # tests), so nothing reached Slack; last_error_code says why. Never recorded as sent.
  STATUSES = %w[pending sent failed cancelled skipped].freeze
  MAX_ATTEMPTS = 10 # mirrors the notifications_attempts_check constraint
  ERROR_CODE_FORMAT = /\A[a-z0-9_]{1,40}\z/

  belongs_to :user

  validates :kind, inclusion: { in: KINDS }
  validates :channel, inclusion: { in: CHANNELS }
  validates :status, inclusion: { in: STATUSES }
  validates :scheduled_for, :due_at, presence: true
  validates :subject_id, presence: true, if: -> { EVENT_KINDS.include?(kind) }
  validates :attempts, numericality: { only_integer: true, in: 0..MAX_ATTEMPTS }
  validates :last_error_code, format: { with: ERROR_CODE_FORMAT }, allow_nil: true
  validates :idempotency_key, presence: true, uniqueness: true, length: { maximum: 100 }

  # A Slack nudge that also goes by email queues its email row (Notifications::Email::Triggers; a no-op while the `email`
  # flag is off). After commit, so a failure there can never touch the transaction that created the Slack row.
  after_create_commit -> { Notifications::Email::Triggers.slack_row_created(self) },
                      if: -> { channel == "slack_dm" && Notifications::Email::FOLLOWS_SLACK_ROW.include?(kind) }

  scope :pending, -> { where(status: "pending") }
  scope :due, ->(now) { pending.where(due_at: ..now) }

  def self.idempotency_key_for(kind:, user_id:, scheduled_for:)
    "#{kind}:#{user_id}:#{scheduled_for.utc.iso8601}"
  end

  STATUSES.each do |name|
    define_method(:"#{name}?") { status == name }
  end
end
