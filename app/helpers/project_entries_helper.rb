# The project menu on the dashboard (dashboard/project_entries) and the project select in the Hackatime pop-up (projects/link). Read-only data, two cheap queries.
module ProjectEntriesHelper
  EntryProject = Data.define(:id, :name, :active)

  # The project select in the Hackatime pop-up: [[name, id], ...] with the active project first, then the oldest first (the order does not change with the choice). Empty with
  # no project yet (linking makes one). The project in hand is always in it, even a closed one the menu leaves out.
  def link_project_choices(project)
    return [] unless project.persisted?

    list = entry_project_list(current_user.active_project&.id)
    list += [ EntryProject.new(id: project.id, name: project.display_name, active: false) ] if list.none? { |entry| entry.id == project.id }
    list.map { |entry| [ entry.name, entry.id ] }
  end

  # Where the shared pop-up loads its Hackatime page when the address asks for it (/dashboard?hackatime=1): the project chosen in the address (?project=, one of
  # theirs), else the active one; with no project at all, the page where linking makes the project.
  def hackatime_modal_src(active)
    chosen = params[:project].presence && current_user.projects.find_by(id: params[:project])
    project = chosen || active
    project ? link_project_path(project.id) : link_projects_path
  end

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
end
