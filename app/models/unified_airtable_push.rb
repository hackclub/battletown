# One approved ship waiting to be created as a new row in the "Approved Projects" table of the Unified YSWS Projects DB, or already created there
# (feature flag `unified_airtable`, app/services/unified_ysws/push.rb). The outbox: approving a ship never talks to Airtable, it only leaves this row
# (UnifiedYsws::Triggers, after the approval has committed), and the push job drains it.
#
# Holds no person and no text: the Airtable row is rebuilt from the ship, its project and its user at push time. `last_error_code` is one of
# ERROR_CODES (short allowlisted codes, never a message or a response body). The statuses:
#   pending       waiting for its turn (or for a retry after `next_attempt_at`)
#   pushed        created in Airtable (`airtable_record_id` says which row), or found there already
#   failed        Airtable refused this one ship (nothing was created); UnifiedYsws::Push.retry_failed puts it back
#   skipped       never sent, and never will be: the ship is not approved any more, or it belongs to staff or a test player (`last_error_code` says)
#   needs_review  it MAY already be in Airtable and the push could not tell; only a person settles it (`resolve_as_pushed!` or `resolve_as_missing!`)
# `in_flight_at` is set (and committed) just before a create request and cleared on any definite answer, so a row that still has it was maybe
# created: it is looked up in Airtable (read only) before it is ever created again.
#
# One row per ship (a unique index): a replayed approval event, or a backfill run twice, never queues a ship twice. A row is never deleted to
# "undo" a push: Battletown cannot change or remove what it created in Airtable (create only).
class UnifiedAirtablePush < ApplicationRecord
  STATUSES = %w[pending pushed failed skipped needs_review].freeze
  SKIP_CODES = %w[not_approved excluded_player].freeze
  ERROR_CODES = (%w[
    rate_limited unauthorized not_found unknown_field invalid_value invalid_request
    connection_failed connection_lost timeout server_error bad_response unexpected_status
    ambiguous_no_lookup exhausted build_failed
  ] + SKIP_CODES).freeze
  MAX_ATTEMPTS = 10 # mirrors unified_airtable_pushes_attempts_check

  belongs_to :ship

  before_validation -> { self.next_attempt_at ||= Time.current }, on: :create

  validates :status, inclusion: { in: STATUSES }
  validates :attempts, numericality: { only_integer: true, in: 0..MAX_ATTEMPTS }
  validates :last_error_code, inclusion: { in: ERROR_CODES }, allow_nil: true
  validates :airtable_record_id, format: { with: Airtable::Client::RECORD_ID }, allow_nil: true

  scope :pending, -> { where(status: "pending") }
  # Waiting, and its time has come.
  scope :due, ->(now) { pending.where(next_attempt_at: ..now) }
  # Maybe created already: a create went out and nothing definite came back.
  scope :in_flight, -> { pending.where.not(in_flight_at: nil) }

  def self.counts = group(:status).count.reverse_merge(STATUSES.index_with(0))

  # A person checked Airtable by hand and the row is there: nothing more to create.
  def resolve_as_pushed!(now: Time.current)
    update!(status: "pushed", pushed_at: now, in_flight_at: nil, last_error_code: nil)
  end

  # A person checked Airtable by hand and the row is not there: one more create may happen (after the usual read-only lookup).
  def resolve_as_missing!(now: Time.current)
    update!(status: "pending", attempts: 0, next_attempt_at: now, in_flight_at: nil, last_error_code: nil)
  end
end
