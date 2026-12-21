# One day's survey entry waiting to be created in the NPS table of the Unified YSWS Projects DB, or already created there (feature flag
# `nps_airtable`, app/services/nps/airtable_push.rb). The outbox: a submit never talks to Airtable, it only leaves this row, and the push job
# drains it. One row per entry, so one Airtable row per person per day.
#
# Holds no email and no text: the row is rebuilt from the response and its user at push time. `last_error_code` is one of ERROR_CODES (short
# allowlisted codes, never a message). The statuses:
#   pending       waiting for its turn (or for a retry after `next_attempt_at`)
#   sent          created in Airtable; `airtable_record_id` says which row
#   failed        Airtable refused this one entry: nothing was created (no record id), or an update of its row was refused (a record id);
#                 `Nps::AirtablePush.retry_failed` puts it back
#   needs_review  it MAY already be in Airtable and we cannot tell, or its row could not be found for an update; only a person settles it
#                 (`resolve_as_sent!` or `resolve_as_missing!`)
# `in_flight_at` is set (and committed) just before a create request and cleared on any definite answer, so a row that still has it was
# maybe created: it is looked up by its marker before it is ever created again.
#
# `update_requested_at` is set when the entry changes (the person added to it the same day) after its row was created, or while the create
# was on its way, and cleared once an update has carried the latest values (`synced_at` says when). A change while the create is still
# waiting needs nothing: the create is built at push time, so it carries the latest values.
class NpsAirtablePush < ApplicationRecord
  STATUSES = %w[pending sent failed needs_review].freeze
  ERROR_CODES = %w[
    rate_limited unauthorized not_found unknown_field invalid_value invalid_request
    connection_failed connection_lost timeout server_error bad_response unexpected_status
    ambiguous_no_lookup exhausted row_missing update_row_missing update_no_lookup
  ].freeze
  # Codes that mean an update could not find the entry's row in Airtable: a person who says the row is there (`resolve_as_sent!`) also drops
  # that update, since asking again would only find nothing again.
  UPDATE_LOST_CODES = %w[row_missing update_row_missing update_no_lookup].freeze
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
  # Created, and the entry has changed since: the row needs an update, and its time has come.
  scope :update_due, ->(now) { where(status: "sent").where.not(update_requested_at: nil).where(next_attempt_at: ..now) }

  def self.counts = group(:status).count.reverse_merge(STATUSES.index_with(0))

  # The text that makes the row findable again in Airtable's Tags, after the configured prefix (the config says the field).
  def marker(config = Airtable::Config.current) = "#{config.marker_prefix}#{push_key}"

  # The entry changed (Nps::DayEntry merged an answer into it). Sets `update_requested_at` when Airtable's copy may now be behind: the row was
  # created, or its create may be on its way with the old values, or an update of it was refused. A create that has not gone out yet, or was
  # refused, needs nothing: it is built at push time. A new request starts a fresh count of attempts.
  def entry_changed!(now: Time.current)
    return if (status == "pending" && in_flight_at.nil?) || (status == "failed" && airtable_record_id.nil?)

    if status == "sent" && update_requested_at.nil?
      update!(update_requested_at: now, attempts: 0, next_attempt_at: now, last_error_code: nil)
    else
      update!(update_requested_at: now)
    end
  end

  # A person checked Airtable by hand and the row is there: nothing more to create. An update that could not find the row is dropped too
  # (UPDATE_LOST_CODES); any other waiting update goes on, looking the row up by its marker.
  def resolve_as_sent!(now: Time.current)
    dropped = UPDATE_LOST_CODES.include?(last_error_code)
    update!(status: "sent", sent_at: sent_at || now, in_flight_at: nil, last_error_code: nil, attempts: 0, next_attempt_at: now,
            update_requested_at: (update_requested_at unless dropped), airtable_record_id: (airtable_record_id unless dropped))
  end

  # A person checked Airtable by hand and the row is not there: one more create may happen, with the entry's latest values.
  def resolve_as_missing!(now: Time.current)
    update!(status: "pending", attempts: 0, next_attempt_at: now, in_flight_at: nil, last_error_code: nil, airtable_record_id: nil,
            update_requested_at: nil)
  end

  private

  def set_defaults
    self.push_key ||= SecureRandom.hex(8)
    self.next_attempt_at ||= Time.current
  end
end
