# Which of the reviewer's to-dos (the positions in Ships::ReviewerNotes' list) the player has ticked on the dashboard. Kept on the ship: a ship has one
# player. It is only a reminder for the dashboard; the ship form always asks for every box again.
class AddTodosDoneToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :todos_done, :jsonb, default: [], null: false
  end
end
