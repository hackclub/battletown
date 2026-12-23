# One object in R2 waiting to be deleted (ImageStore::Deletions). Written in the same transaction that removes or replaces the row that pointed at it.
# It holds an opaque random key and counters, nothing about a person, so it needs no entry in Privacy::Deleter.
class R2Deletion < ApplicationRecord
  # Attempts after which a deletion is called stuck on the admin page (it is still retried, hourly).
  STUCK_AFTER = 10
  # How long a finished row is kept for the page before it is pruned.
  KEEP_FINISHED_DAYS = 14

  scope :pending, -> { where(deleted_at: nil) }
  scope :stuck, -> { pending.where(attempts: STUCK_AFTER..) }
  scope :finished, -> { where.not(deleted_at: nil) }
end
