# One record from another program that already APPROVED a person's time on a Hackatime name (Ships::DoubleClaimFloor writes it, from the Unified YSWS DB).
# The name then counts only from the day after `cutoff_date` (DAYS_AFTER_CUTOFF, one place to change). The row belongs to the person and the name, never to one
# ship. Rows are kept for good: staff lift one with a typed reason and it stops counting. Behind the Flipper flag `double_claim_floor`: with it off every reader
# behaves as if there were no rows, and none touches the table (it may not exist yet during a deploy).
class HackatimeNameFloor < ApplicationRecord
  # Decision 2: time coded ON the cutoff date is left out too, so the name counts from the day after. Set to 0 to count the cutoff day itself.
  DAYS_AFTER_CUTOFF = 1
  SOURCES = %w[approved_at].freeze

  belongs_to :user
  belongs_to :lifted_by, class_name: "User", optional: true, foreign_key: :lifted_by_id # no database key: see the migration

  validates :hackatime_project, presence: true
  validates :cutoff_source, inclusion: { in: SOURCES }
  validates :source_record_id, presence: true
  validates :lifted_reason, length: { maximum: 200 }

  scope :standing, -> { where(lifted_at: nil) }

  before_create { self.date_history = [ { "date" => cutoff_date.iso8601, "at" => Time.current.utc.iso8601(6) } ] if date_history.blank? }

  # The flag. A loop that asks many times (reminders, the Loops sync) wraps itself in `reading_flag_once`, so Flipper is asked once, not per window.
  def self.enabled?
    held = Thread.current[:name_floor_flag]
    held.nil? ? Features.enabled?(:double_claim_floor) : held
  end

  def self.reading_flag_once
    previous = Thread.current[:name_floor_flag]
    Thread.current[:name_floor_flag] = Features.enabled?(:double_claim_floor)
    yield
  ensure
    Thread.current[:name_floor_flag] = previous
  end

  # False while the table is not there yet (the code is deployed before its migration ran): nothing reads it then. Logged once per process.
  def self.table_ready?
    return true if @table_ready

    @table_ready = connection.data_source_exists?(table_name) && connection.data_source_exists?("ship_cutoff_changes")
    return true if @table_ready

    unless @table_missing_logged
      @table_missing_logged = true
      Rails.logger.warn("double_claim_floor is on but the cutoff tables are missing: no cutoff is read until the migration runs")
    end
    false
  rescue ActiveRecord::ActiveRecordError
    false
  end

  # { name => the first local date that counts }, the latest standing cutoff per name; {} with the flag off or the table missing. `force` reads the rows
  # whatever the flag says: Ships::DoubleClaimFloor does, because Undo and the notes must keep working while cutoffs exist and the flag has since been turned off.
  def self.counts_from(user_id, names, force: false)
    return {} if names.blank? || !table_ready? || !(force || enabled?)

    standing.where(user_id: user_id, hackatime_project: names).group(:hackatime_project).maximum(:cutoff_date).transform_values { |date| date + DAYS_AFTER_CUTOFF }
  end

  # The same, as the cutoffs stood at the moment `at`: the rows that existed then and were not lifted by then, each with the date it held then.
  def self.counts_at(user_id, names, at:)
    return {} if names.blank? || at.nil? || !table_ready?

    where(user_id: user_id, hackatime_project: names).where("created_at <= ?", at).where("lifted_at IS NULL OR lifted_at > ?", at).each_with_object({}) do |row, found|
      date = row.date_at(at)
      found[row.hackatime_project] = [ found[row.hackatime_project], date + DAYS_AFTER_CUTOFF ].compact.max if date
    end
  end

  # The cutoff date this row held at `at` (the newest history entry from then or before), nil when it did not exist yet.
  def date_at(at)
    return (created_at <= at ? cutoff_date : nil) if date_history.blank? # a row from before the history existed

    entry = Array(date_history).select { |item| Time.iso8601(item["at"]) <= at }.max_by { |item| item["at"] }
    entry ? Date.iso8601(entry["date"]) : nil
  end

  # The record's approval date moved: keep the old one in the history.
  def move_to!(date, now: Time.current)
    update!(cutoff_date: date, date_history: Array(date_history) + [ { "date" => date.iso8601, "at" => now.utc.iso8601(6) } ])
  end

  # Lifted by the app itself (the record is gone or lost its date), not by staff: it may count again if the record comes back.
  def lifted_by_system? = lifted? && lifted_by_id.nil?

  def lifted? = lifted_at.present?
end
