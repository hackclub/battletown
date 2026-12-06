# One person in one team. Unique per user (one team at a time). Deleted with the user or the team by the database
# (ON DELETE CASCADE); write through Teams::Crew.
class TeamMembership < ApplicationRecord
  belongs_to :team
  belongs_to :user

  validates :joined_at, presence: true
  validates :user_id, uniqueness: true
end
