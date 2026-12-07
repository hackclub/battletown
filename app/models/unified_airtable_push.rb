# One approved ship waiting to be created as a new row in Battletown's YSWS submission base, or already created there (feature flag
# `unified_airtable`, app/services/unified_ysws/push.rb). The outbox: approving a ship never talks to Airtable or Hack Club Auth, it only leaves this
# row (UnifiedYsws::Triggers, after the approval has committed), and the push job drains it.
#
# Holds no person and no text: the Airtable row is built at push time from the ship and from Hack Club Auth (the player's stored sign-in token),
# and lives only in that request. `last_error_code` is one of ERROR_CODES (short allowlisted codes, never a message or a response body).
# The statuses:
#   pending          waiting for its turn (or for a retry after `next_attempt_at`)
#   awaiting_signin  the player has to sign in again first (no usable Hack Club Auth token, or a detail missing there); tried again daily and as
#                    soon as they sign in; a person looks at it after the configured days (`awaiting_since`)
#   awaiting_eligibility  approved, but the player is not verified with Hack Club or not YSWS eligible (`last_error_code`: not_verified or
#                    not_eligible). Nothing is sent and nothing is read from Hack Club Auth; checked again daily and the moment their
#                    verification or eligibility changes (UnifiedYsws::Push.eligibility_changed). Never expires: it waits as long as it takes.
#   pushed           created in Airtable (`airtable_record_id` says which row), or found there already
#   failed           gave up after too many tries that surely created nothing; UnifiedYsws::Push.retry_failed puts it back
#   skipped          never sent, and never will be: the ship is not approved any more, or it belongs to staff or a test player (`last_error_code`)
#   needs_review     only a person can move it on: it MAY already be in Airtable, something the row needs is missing, or Airtable kept refusing
#                    this one ship (`last_error_code` says what: exhausted, no_screenshot, screenshot_needs_consent, refused_422 ...);
#                    `resolve_as_pushed!` or `resolve_as_missing!`
# `in_flight_at` is set (and committed) just before a create request and cleared on any definite answer: it makes the next try wait the settle time.
# `create_attempted_at` is set with it the first time and NEVER cleared: every later try of a row that has it begins with the exact lookup by
# "Battletown Ship ID" (read only) and creates only when that finds nothing, whatever a person or a review did with the row in between.
#
# One row per ship and one per Airtable record (unique indexes). A row is never deleted to "undo" a push: Battletown cannot change or remove what it
# created in Airtable (create only).
class UnifiedAirtablePush < ApplicationRecord
  STATUSES = %w[pending awaiting_signin awaiting_eligibility pushed failed skipped needs_review].freeze
  # Statuses the push picks up when their time has come.
  WAITING = %w[pending awaiting_signin awaiting_eligibility].freeze
  # Why a ship is held back from Unified: the player is not verified, or verified but not YSWS eligible.
  ELIGIBILITY_CODES = %w[not_verified not_eligible].freeze
  SKIP_CODES = %w[not_approved excluded_player].freeze
  # Why a row waits for a sign-in: no usable token, the token was refused, or Hack Club Auth has no name, birthday or address for them.
  SIGNIN_CODES = %w[no_credential hca_unauthorized hca_not_available missing_name missing_birthday missing_address].freeze
  # Why a row waits for a person, besides an unclear create: things signing in cannot fix.
  REVIEW_CODES = %w[ambiguous_no_lookup exhausted signin_expired no_screenshot screenshot_needs_consent screenshot_not_in_r2 no_playable_url no_email
                    duplicate_rows refused_422 refused_4xx simulated_time].freeze
  ERROR_CODES = (ELIGIBILITY_CODES + %w[
    rate_limited unauthorized not_found unknown_field invalid_value invalid_request
    connection_failed connection_lost timeout server_error bad_response unexpected_status
    build_failed hca_unavailable screenshot_unavailable
  ] + SKIP_CODES + SIGNIN_CODES + REVIEW_CODES).uniq.freeze
  MAX_ATTEMPTS = 10 # mirrors unified_airtable_pushes_attempts_check

  belongs_to :ship

  before_validation -> { self.next_attempt_at ||= Time.current }, on: :create

  validates :status, inclusion: { in: STATUSES }
  validates :attempts, numericality: { only_integer: true, in: 0..MAX_ATTEMPTS }
  validates :last_error_code, inclusion: { in: ERROR_CODES }, allow_nil: true
  validates :airtable_record_id, format: { with: Airtable::Client::RECORD_ID }, allow_nil: true

  scope :pending, -> { where(status: "pending") }
  # Waiting (for its turn or for a sign-in), and its time has come.
  scope :due, ->(now) { where(status: WAITING, next_attempt_at: ..now) }
  # Maybe created already: a create went out and nothing definite came back.
  scope :in_flight, -> { where(status: WAITING).where.not(in_flight_at: nil) }

  # A create was sent for this ship at some point: it is looked up before any other create.
  def create_attempted? = create_attempted_at.present?

  def self.counts = group(:status).count.reverse_merge(STATUSES.index_with(0))

  # A person checked Airtable by hand and the row is there: nothing more to create.
  def resolve_as_pushed!(now: Time.current)
    update!(status: "pushed", pushed_at: now, in_flight_at: nil, awaiting_since: nil, refusals: 0, first_refused_at: nil, last_error_code: nil)
  end

  # A person asks for one more try (they did not find the row in Airtable, or fixed what was missing). It never creates blindly: a row a create
  # was ever sent for keeps `create_attempted_at`, so the try begins with the exact "Battletown Ship ID" lookup and creates only if that finds nothing.
  def resolve_as_missing!(now: Time.current)
    update!(status: "pending", attempts: 0, refusals: 0, first_refused_at: nil, next_attempt_at: now, in_flight_at: nil, awaiting_since: nil,
            last_error_code: nil)
  end
end
