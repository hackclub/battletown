# The way from the dashboard to the projects page (dashboard/project_entries). Read-only data, each one cheap query (two for the menu).
module ProjectEntriesHelper
  # The name menu shows this many projects; past it the "All projects" link at the end of the menu is the way to the rest.
  ENTRY_MENU_LIMIT = 6

  EntryProject = Data.define(:id, :name, :active)

  # The player's live projects for the switcher menu: the active one first, then the oldest first. A project a rejection closed is left out (it cannot
  # take new ships, so switching to it is a dead end), unless it is the active one, which the band is showing anyway. Names only: two queries, and none
  # when the player has no project.
  def entry_project_list(active_id)
    projects = current_user.projects.select(:id, :name, :active, :created_at).to_a
    return [] if projects.empty?

    decided = current_user.ships.where(project_id: projects.map(&:id), status: Ship::DECISION_STATUSES).select(:id, :project_id, :status, :reviewed_at, :submitted_at).group_by(&:project_id)
    projects.sort_by { |project| [ project.id == active_id ? 0 : 1, project.created_at, project.id ] }
            .reject { |project| project.id != active_id && Project.decision_ship(decided.fetch(project.id, []), "rejected") }
            .map { |project| EntryProject.new(id: project.id, name: project.display_name, active: project.id == active_id) }
  end

  # The count of the player's projects (one query): the "All projects" link shows it from two.
  def entry_live_project_count = current_user.projects.count
end
