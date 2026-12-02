# One row of the hours ledger: coded time in integer seconds for one user on one local date. Append-only: a persisted
# row is read-only, and a mistake is corrected with a new `adjustment` row (negative or positive seconds and a note).
# Write through Hours::Credit (it enforces the daily cap, the backfill window and idempotency); read through
# Hours::Totals. Holds no personal data beyond the user reference: `hackatime_project` is only the project NAME and
# `created_by` is a short operator tag such as "rake:credit". Rows are deleted with the user by the database
# (ON DELETE CASCADE), not by the model, so there is no `dependent:` here and no delete trigger.
class HourEntry < ApplicationRecord
  SOURCES = %w[hackatime manual adjustment].freeze
  MAX_SECONDS = 86_400
  CREATED_BY_FORMAT = /\A[a-z0-9_:.-]{1,40}\z/

  belongs_to :user

  # The ledger rows that count toward play: Hackatime time only from a project the player has linked to one of their Battletown
  # projects (hackatime_links: user_id + hackatime_project, the same pairing Projects::CodedTime joins on), plus every row that is
  # not Hackatime time (manual credits and admin adjustments are deliberate staff corrections, so they stay counted). A Hackatime
  # row with no project name is unlinked. Hours::Totals applies this to every player-facing read; the sticker-unlock work can call
  # `HourEntry.counted_toward_play` (or go through Hours::Totals) for linked-only time.
  scope :counted_toward_play, lambda {
    where("hour_entries.source <> 'hackatime' OR EXISTS (SELECT 1 FROM hackatime_links " \
          "WHERE hackatime_links.user_id = hour_entries.user_id AND hackatime_links.hackatime_project = hour_entries.hackatime_project)")
  }

  validates :source, inclusion: { in: SOURCES }
  validates :seconds, numericality: { only_integer: true, other_than: 0, in: -MAX_SECONDS..MAX_SECONDS }
  validates :seconds, numericality: { greater_than: 0, message: "must be positive unless the source is an adjustment" },
                      unless: -> { source == "adjustment" }
  validates :local_date, presence: true
  validates :idempotency_key, presence: true, length: { maximum: 120 }
  validates :hackatime_project, length: { in: 1..120 }, allow_nil: true
  validates :note, presence: true, unless: -> { source == "hackatime" }
  validates :note, length: { maximum: 200 }
  validates :created_by, format: { with: CREATED_BY_FORMAT }, allow_nil: true

  # Coded time just arrived, so who is fighting the boss may have changed: tell the live stage (Bosses::Live, throttled, never raises) once
  # the transaction has committed, never inside it.
  after_commit(on: :create) { Bosses::Live.hours_changed }

  # Immutable once persisted (see above).
  def readonly? = persisted? || super
end
