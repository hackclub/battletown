# One answer waiting to be created in the NPS table of the Unified YSWS Projects DB, or already created there (feature flag `nps_airtable`,
# app/services/nps/airtable_push.rb). The outbox: a submit never talks to Airtable, it only leaves this row, and the push job drains it.
#
# Holds no email and no text: the row is rebuilt from the response and its user at push time. `last_error_code` is one of ERROR_CODES (short
# allowlisted codes, never a message). The statuses:
#   pending       waiting for its turn (or for a retry after `next_attempt_at`)
#   sent          created in Airtable; `airtable_record_id` says which row
#   failed        Airtable refused this one answer (nothing was created); `Nps::AirtablePush.retry_failed` puts it back
#   needs_review  it MAY already be in Airtable and we cannot tell; only a person settles it (`resolve_as_sent!` or `resolve_as_missing!`)
# `in_flight_at` is set (and committed) just before a create request and cleared on any definite answer, so a row that still has it was
# maybe created: it is looked up by its marker before it is ever created again.
class NpsAirtablePush < ApplicationRecord
  STATUSES = %w[pending sent failed needs_review].freeze
  ERROR_CODES = %w[
    rate_limited unauthorized not_found unknown_field invalid_value invalid_request
    connection_failed connection_lost timeout server_error bad_response unexpected_status
    ambiguous_no_lookup exhausted
  ].freeze
  MAX_ATTEMPTS = 10 # mirrors nps_airtable_pushes_attempts_check

  belongs_to :nps_response

  before_validation :set_defaults, on: :create

  validates :status, inclusion: { in: STATUSES }
  validates :attempts, numericality: { only_integer: true, in: 0..MAX_ATTEMPTS }
  validates :last_error_code, inclusion: { in: ERROR_CODES }, allow_nil: true
  validates :push_key, format: { with: /\A[0-9a-f]{16}\z/ }, uniqueness: true

  scope :pending, -> { where(status: "pending") }
  # Waiting, and its time has come.
  scope :due, ->(now) { pending.where(next_attempt_at: ..now) }
  # Maybe created already: a create went out and nothing definite came back.
  scope :in_flight, -> { pending.where.not(in_flight_at: nil) }

  def self.counts = group(:status).count.reverse_merge(STATUSES.index_with(0))

  # The text that makes the row findable again in Airtable's Tags, after the configured prefix (the config says the field).
  def marker(config = Airtable::Config.current) = "#{config.marker_prefix}#{push_key}"

  # A person checked Airtable by hand and the row is there: nothing more to create.
  def resolve_as_sent!(now: Time.current)
    update!(status: "sent", sent_at: now, in_flight_at: nil, last_error_code: nil)
  end

  # A person checked Airtable by hand and the row is not there: one more create may happen.
  def resolve_as_missing!(now: Time.current)
    update!(status: "pending", attempts: 0, next_attempt_at: now, in_flight_at: nil, last_error_code: nil)
  end

  private

  def set_defaults
    self.push_key ||= SecureRandom.hex(8)
    self.next_attempt_at ||= Time.current
  end
end
