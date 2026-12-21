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
  scope :counted_toward_play, -> { where(counted_toward_play_sql) }

  # The same rule as a SQL condition for raw queries (admin figures); `table` is the alias the ledger has in the query.
  def self.counted_toward_play_sql(table = "hour_entries")
    "(#{table}.source <> 'hackatime' OR EXISTS (SELECT 1 FROM hackatime_links " \
      "WHERE hackatime_links.user_id = #{table}.user_id AND hackatime_links.hackatime_project = #{table}.hackatime_project))"
  end

  # Staff simulation (StaffSimulation, /admin/users/simulated-time): time a staff member put on their OWN account to see what players see. Those
  # rows are `adjustment` rows tagged `created_by` "staff:simulation:<user id>" (the add and the reset alike, so they net out). They count for
  # that staff member's own screens, and are left out of everything other people see or are paid from (the boss stage, teammates' bonus,
  # Plinko, quests, someone else's view of the profile streak).
  # The pattern is always a bound value: written into SQL that is also sanitized with named binds, ":simulation" would read as a bind name.
  STAFF_SIMULATION_PREFIX = "staff:simulation:".freeze
  STAFF_SIMULATION_LIKE = "#{STAFF_SIMULATION_PREFIX}%".freeze
  scope :staff_simulation, -> { where("hour_entries.created_by LIKE ?", STAFF_SIMULATION_LIKE) }
  scope :without_staff_simulation, -> { where("hour_entries.created_by IS NULL OR hour_entries.created_by NOT LIKE ?", STAFF_SIMULATION_LIKE) }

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

  # The first Hackatime time a player ever gets is a Loops event (Loops::UserSync, "started coding"): they are due for the next run. Only that first row asks,
  # with one cheap EXISTS, so the hourly sync does not send everyone to Airtable.
  after_commit(on: :create) { user&.flag_loops_resync! if first_hackatime_time? }

  # Immutable once persisted (see above).
  def readonly? = persisted? || super

  private

  def first_hackatime_time?
    source == "hackatime" && seconds.to_i.positive? && hackatime_project.present? &&
      !HourEntry.where(user_id: user_id, source: "hackatime").where("seconds > 0").where.not(id: id).exists?
  end
end
