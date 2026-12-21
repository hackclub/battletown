# What a reviewer asks for next time when approving a ship ("move your playable link to a GitHub release"): to-dos for the player's next ship, one text
# each like `review_todos`. The ship stays approved and paid; the next ship's review asks whether they were done.
class AddNextTimeTodosToShips < ActiveRecord::Migration[8.1]
  def change
    add_column :ships, :next_time_todos, :jsonb, default: [], null: false
    add_check_constraint :ships, "jsonb_typeof(next_time_todos) = 'array'", name: "ships_next_time_todos_check"
    add_check_constraint :ships, "next_time_todos = '[]'::jsonb OR status::text = 'approved'", name: "ships_next_time_todos_approved_check"
  end
end
