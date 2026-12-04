# A personal crew invite: made by one crew member for one person, found by its random token. Only the invitee can use it, and using it
# joins at once (no approval). Written only through Teams::Invites.
class TeamInvite < ApplicationRecord
  belongs_to :team
  belongs_to :inviter, class_name: "User"
  belongs_to :invitee, class_name: "User"

  validates :token, format: { with: Team::TOKEN_FORMAT }, uniqueness: true
  validates :expires_at, presence: true

  scope :open, -> { where(accepted_at: nil).where("expires_at > ?", Time.current) }

  def active?(now = Time.current) = accepted_at.nil? && expires_at > now
end
