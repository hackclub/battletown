# A ship that is rejected after its boss has already been defeated keeps its hours spent: those hours helped to bring that boss down, so they must
# not be shipped again onto the next boss (Ships::Reject sets this under the boss chain lock; Ships::Window and Bosses::Preview treat the window
# as covered). Only a rejected ship can carry it. Expand only: old code ignores the column and every existing row is false.
class AddHoursSpentToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :hours_spent, :boolean, default: false, null: false
    add_check_constraint :ships, "NOT hours_spent OR status = 'rejected'", name: "ships_hours_spent_rejected_check"
  end
end
