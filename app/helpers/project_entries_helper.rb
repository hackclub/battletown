# The way from the dashboard to the projects page (dashboard/project_entries). Read-only data, one cheap query.
module ProjectEntriesHelper
  # The count of the player's projects (one query): the "All projects" link shows it from two.
  def entry_live_project_count = current_user.projects.count
end
