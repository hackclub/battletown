# A staff member's personal token for the admin MCP server (AdminMcp, Admin::McpController). The token is `btat_` and 32 random bytes, shown once;
# only its SHA-256 is kept. It works only while it is not revoked and its owner is still staff (User#admin?, read on every request). Made and revoked
# on /admin/tokens (Admin::TokensController), each written to the audit trail. After Save Point's AdminToken.
class AdminToken < ApplicationRecord
  PREFIX = "btat_".freeze
  # The prefix and 32 bytes in base64url (43 characters).
  PATTERN = /\A#{PREFIX}[A-Za-z0-9_-]{43}\z/
  NAME_MAX = 60

  belongs_to :user

  normalizes :name, with: ->(name) { name.to_s.gsub(/[[:cntrl:]]/, " ").squish }

  validates :name, presence: { message: "is needed: say what the token is for" }, length: { maximum: NAME_MAX }
  validates :token_digest, presence: true, uniqueness: true

  scope :active, -> { where(revoked_at: nil) }
  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

  def self.digest(token) = Digest::SHA256.hexdigest(token.to_s)

  # Makes a token for `user` and returns [token text, record]. The text is never stored, so this is the only time it can be read.
  def self.generate!(user:, name:)
    token = "#{PREFIX}#{SecureRandom.urlsafe_base64(32)}"
    [ token, create!(user: user, name: name, token_digest: digest(token)) ]
  end

  # The unrevoked token with this text, or nil. Whether its owner is still staff is the caller's to check.
  def self.authenticate(token)
    return unless token.to_s.match?(PATTERN)

    active.includes(:user).find_by(token_digest: digest(token))
  end

  def revoked? = revoked_at.present?

  def revoke! = (update!(revoked_at: Time.current) unless revoked?)

  # Noted at most once a minute, so a busy session does not write on every call.
  def used!
    update_columns(last_used_at: Time.current) if last_used_at.nil? || last_used_at < 1.minute.ago
  end
end
