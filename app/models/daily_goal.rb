# One change of a player's own daily goal (Game::DailyGoals): from `personal_goal_starts_on`, one of their own local dates (always the day after the
# change was saved), their goal is `personal_goal_minutes` a day. Written only by Game::DailyGoals.change; deleted with the user. A number the player
# chose and the date they chose it for: personal data, so the columns are named to match filter_parameters (:personal_goal) and never print in a log.
class DailyGoal < ApplicationRecord
  belongs_to :user

  validates :personal_goal_starts_on, presence: true
  validates :personal_goal_minutes, numericality: { only_integer: true, in: 1..1440 }
end
