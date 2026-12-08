# One "Skip for now" in the commit pop-up: the player chose not to commit the coding they have done on a project so far. It starts that project's
# uncommitted-time clock over (see Dashboard::CommitProgress), the same as a commit found on GitHub.
class CommitSkip < ApplicationRecord
  belongs_to :user
  belongs_to :project

  # When the player last skipped on this project, or nil.
  def self.last_at(user_id:, project_id:) = where(user_id: user_id, project_id: project_id).maximum(:created_at)
end
