# A project needs no name to exist: "Add a project" makes one at once, and it takes its name from the first Hackatime project linked
# to it (or the person names it on the edit page). Until then the name is an empty string and the app shows "Your project".
class AllowProjectsWithoutAName < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :projects, name: "projects_name_check"
    add_check_constraint :projects, "char_length(name) <= 60", name: "projects_name_check"
  end

  def down
    remove_check_constraint :projects, name: "projects_name_check"
    add_check_constraint :projects, "char_length(name) BETWEEN 1 AND 60 AND btrim(name) <> ''", name: "projects_name_check"
  end
end
