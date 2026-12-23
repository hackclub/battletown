# A player can ship again while their previous ship on the same project is still waiting: a project may hold one waiting (submitted) ship and one
# draft, or two waiting ships. The old index allowed one open ship of either kind. The database now keeps only "one draft per project"; the cap of
# two open ships is checked under the project lock (Ships::Submit) and by Ship's own validation.
class AllowASecondOpenShipPerProject < ActiveRecord::Migration[8.1]
  def up
    remove_index :ships, name: "index_ships_one_open_per_project"
    add_index :ships, :project_id, unique: true, where: "status = 'draft'", name: "index_ships_one_draft_per_project"
  end

  def down
    remove_index :ships, name: "index_ships_one_draft_per_project"
    add_index :ships, :project_id, unique: true, where: "status IN ('draft', 'submitted')", name: "index_ships_one_open_per_project"
  end
end
