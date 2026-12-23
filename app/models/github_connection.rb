# A player's link to their GitHub account (db/migrate/*_create_github_connections.rb). Identity is the GitHub user id. The token is encrypted at rest
# and never logged. Scope is `read:user` only: it is enough to know who the player is and to read the public commits of public repositories. Reading
# commits of a private repository would need the `repo` scope, which gives far more access than a commit mark deserves, so private repositories are
# not supported (the ship page needs a public repository anyway).
class GithubConnection < ApplicationRecord
  SCOPE = "read:user".freeze
  UID_FORMAT = /\A[0-9]{1,20}\z/
  LOGIN_FORMAT = /\A[A-Za-z0-9-]{1,39}\z/

  belongs_to :user

  encrypts :access_token

  validates :user_id, uniqueness: true
  validates :github_uid, presence: true, format: { with: UID_FORMAT }, uniqueness: true
  validates :login, presence: true, format: { with: LOGIN_FORMAT }
  validates :access_token, presence: true
  validates :connected_at, presence: true
  validates :scopes, length: { maximum: 100 }

  # Connecting GitHub ends "I don't use GitHub" (User#github_opted_out?): the pop-up goes back to finding commits for them.
  # Asks the database rather than the loaded user, which may predate the opt-out (a player can now opt out while connected).
  after_save { User.where(id: user_id).where.not(github_opt_out_at: nil).update_all(github_opt_out_at: nil) }

  def mark_needs_reconnect! = update!(needs_reconnect: true)
end
