# The daily goal now goes up to 5 hours a day (Onboarding::DailyTime::PACES, User::PACES): the check constraint learns 300.
class AllowFiveHourPace < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :users, name: "users_pace_minutes_check"
    add_check_constraint :users, "pace_minutes IS NULL OR pace_minutes IN (15, 30, 45, 60, 90, 120, 180, 240, 300)", name: "users_pace_minutes_check"
  end

  def down
    remove_check_constraint :users, name: "users_pace_minutes_check"
    add_check_constraint :users, "pace_minutes IS NULL OR pace_minutes IN (15, 30, 45, 60, 90, 120, 180, 240)", name: "users_pace_minutes_check"
  end
end
