# One commit mark the player skipped on one of their local days (see Dashboard::CommitProgress).
class CommitSkip < ApplicationRecord
  belongs_to :user

  validates :day, presence: true
  validates :mark, numericality: { only_integer: true, in: 1..24 }
end
