# Days of a Hackatime name that another program already counted, as a date range (the Terra format "Hackatime Projects: name 10/12/2026-10/18/2026" in a Unified
# YSWS DB record of the same person). Ships::ShippedElsewhere writes it before anything is shown, and Ships::Window leaves those days out of what a project can ship
# (behind the Flipper flag `trim_shipped_elsewhere`, and only where the cutoff tables are there). Unlike a HackatimeNameFloor it removes days in the middle, never
# everything before a date. The row belongs to the person and the name, never to one ship.
class HackatimeNameRange < ApplicationRecord
  belongs_to :user

  validates :hackatime_project, :source_record_id, presence: true
  validates :to_date, comparison: { greater_than_or_equal_to: :from_date }

  scope :standing, -> { where(lifted_at: nil) }

  def self.enabled? = Features.enabled?(:trim_shipped_elsewhere) && HackatimeNameFloor.enabled?

  def self.table_ready?
    return true if @table_ready

    @table_ready = connection.data_source_exists?(table_name)
  rescue ActiveRecord::ActiveRecordError
    false
  end

  # { name => [Date range, ...] } for the standing rows of the names; {} with the flag off or the table missing. `force` reads them whatever the flag says (a ship's replay).
  def self.ranges_for(user_id, names, force: false)
    return {} if names.blank? || !table_ready? || !(force || enabled?)

    standing.where(user_id: user_id, hackatime_project: names).pluck(:hackatime_project, :from_date, :to_date).each_with_object({}) do |(name, from, to), found|
      (found[name] ||= []) << (from..to)
    end
  end

  # The same, as the rows stood at the moment `at` (a ship's replay: the ranges that existed when it was submitted).
  def self.ranges_at(user_id, names, at:)
    return {} if names.blank? || at.nil? || !table_ready?

    where(user_id: user_id, hackatime_project: names).where("created_at <= ?", at).where("lifted_at IS NULL OR lifted_at > ?", at)
      .pluck(:hackatime_project, :from_date, :to_date).each_with_object({}) { |(name, from, to), found| (found[name] ||= []) << (from..to) }
  end
end
