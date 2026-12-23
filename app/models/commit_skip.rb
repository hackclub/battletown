# One "I've committed" in the commit pop-up (kind "committed"): the player says they committed a project's work, for a git host where no commit can be
# found. It starts that project's uncommitted-time clock over (see Dashboard::CommitProgress), the same as a commit found on GitHub. Kind "skip" belonged to
# the removed "Skip for now" button; no new ones are written, and old rows still count for the clock.
class CommitSkip < ApplicationRecord
  belongs_to :user
  belongs_to :project

  # When the player last skipped or committed on this project, or nil.
  def self.last_at(user_id:, project_id:) = where(user_id: user_id, project_id: project_id).maximum(:created_at)
end
