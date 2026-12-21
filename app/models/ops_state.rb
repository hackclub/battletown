# A small key/value row the ops watchdog keeps in the database so it survives restarts: the revision the web process booted on, and when each problem was
# last sent to staff. `changed_at` is when the value last changed (or, for an alert, when it was sent). Holds nothing about a person.
class OpsState < ApplicationRecord
  validates :key, presence: true, length: { maximum: 120 }, uniqueness: true

  def self.read(key) = find_by(key: key)

  # Sets the value; `changed_at` moves only when the value differs from what was there (or `force`), so "how long has it been this" is answerable.
  def self.write(key, value, now: Time.current, force: false)
    row = find_or_initialize_by(key: key)
    row.changed_at = now if row.new_record? || row.value != value.to_s || force
    row.value = value.to_s
    row.save!
    row
  rescue ActiveRecord::RecordNotUnique
    retry
  end
end
