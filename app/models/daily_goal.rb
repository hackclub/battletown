# One change of a player's own daily goal (Game::DailyGoals): from `starts_on`, one of their own local dates (always the day after the
# change was saved), their goal is `minutes` a day. Written only by Game::DailyGoals.change; deleted with the user. Holds a date and a
# number of minutes the player chose (personal data: filtered from the logs, deleted with the person).
class DailyGoal < ApplicationRecord
  belongs_to :user

  validates :starts_on, presence: true, uniqueness: { scope: :user_id }
  validates :minutes, numericality: { only_integer: true, in: 1..1440 }
end
