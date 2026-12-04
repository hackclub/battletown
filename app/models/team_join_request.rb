# Someone opened a crew's general link and asked to join. Any member of the crew can accept or decline (the first answer wins).
# Written only through Teams::Invites. The random token is what links in the app and in the Slack DM carry (never the row number).
class TeamJoinRequest < ApplicationRecord
  STATUSES = %w[pending accepted declined].freeze

  belongs_to :team
  belongs_to :user
  belongs_to :decided_by, class_name: "User", optional: true

  validates :status, inclusion: { in: STATUSES }
  validates :token, format: { with: Team::TOKEN_FORMAT }, uniqueness: true

  before_validation { self.token ||= Team.new_token }

  scope :pending, -> { where(status: "pending") }

  def pending? = status == "pending"

  # What the links carry: a short random token (never the row number). The request stops answering to it when it is too old.
  def decision_token = token

  def self.find_by_decision_token(token, config: Teams::Config.current, now: Time.current)
    return unless token.is_a?(String) && token.match?(Team::TOKEN_FORMAT)

    found = find_by(token: token)
    found unless found.nil? || found.expired?(config, now)
  end

  def expired?(config = Teams::Config.current, now = Time.current) = created_at + config.request_ttl_seconds <= now
end
