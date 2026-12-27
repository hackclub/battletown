# Archiving projects is gone: every project is an ordinary one, and the code no longer reads or writes projects.status. A project archived while the
# feature existed comes back as a normal project, and a player left with projects but none active gets one again (the unique index allows one).
#
#   1. status 'archived' becomes 'active' (the `projects_active_not_archived_check` constraint needs that before a project may be flagged active)
#   2. a user with projects and no active one gets the project that was archived most recently (updated_at) active, else the newest
#
# Plain SQL, no models. Running it twice changes nothing. `down` does nothing: there is no telling which projects were archived any more. The
# status column and its two checks stay for now; dropping them later needs `ignored_columns` first and the drop a release after that.
class BringArchivedProjectsBack < ActiveRecord::Migration[8.1]
  def up
    self.class.bring_back(connection)
  end

  def down
    # Nothing to undo: the old code treats every status 'active' project as a live one.
  end

  # Returns [projects that were archived, users who got an active project].
  def self.bring_back(connection)
    # Chosen before the status changes, so a project archived most recently is still known to have been archived.
    picks = connection.uncached { connection.select_values(<<~SQL.squish) }.map(&:to_i)
      SELECT DISTINCT ON (p.user_id) p.id
      FROM projects p
      WHERE NOT EXISTS (SELECT 1 FROM projects a WHERE a.user_id = p.user_id AND a.active)
      ORDER BY p.user_id, (p.status = 'archived') DESC, p.updated_at DESC, p.id DESC
    SQL
    archived = connection.exec_update("UPDATE projects SET status = 'active' WHERE status <> 'active'")
    connection.exec_update("UPDATE projects SET active = TRUE WHERE id IN (#{picks.join(',')})") if picks.any?
    [ archived, picks.size ]
  end
end
