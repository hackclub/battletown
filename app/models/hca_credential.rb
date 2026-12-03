# The Hack Club Auth access token a player signed in with, kept (encrypted, server side only) so the checkout can read their saved
# shipping addresses with it (projects/battletown/plans/address-flow.md). It is the sign-in token: broader than addresses, so
# the rules are strict.
#
#   - Access token only. The refresh token is never stored, so nothing can renew it behind the person's back.
#   - Never used past MAX_LIFETIME after it was captured, whatever Hack Club Auth says (`expires_at` is the earlier of the two).
#   - Used only by Orders::AddressOffers, through Hca::Me.addresses, which reads nothing but identity.addresses, and by the push of approved
#     ships to the YSWS submission base (UnifiedYsws::Sources, flag `unified_airtable`), through Hca::Me.identity, which reads the name, primary
#     email, birthday and primary address and keeps none of them.
#   - Not deleted when it expires: an expired row stays but is never used again (`usable?`). It is replaced by the next sign-in's
#     token, deleted when Hack Club Auth answers 401 (the token is dead), deleted on sign-out once Hack Club Auth has revoked it (else
#     marked unusable: Hca::Credentials.sign_out), and deleted with the person (ON DELETE CASCADE; the data-deletion service).
#   - Never in a cookie, session, log, flash, analytics event or error text. Encrypted attributes stay out of #inspect.
class HcaCredential < ApplicationRecord
  MAX_LIFETIME = 30.days
  # Only a credential that can read addresses is worth keeping; an `address` grant is part of the sign-in scopes.
  REQUIRED_SCOPE = "address".freeze
  TOKEN_MAX = 1000

  belongs_to :user

  encrypts :access_token

  validates :user_id, uniqueness: true
  validates :access_token, presence: true, length: { maximum: TOKEN_MAX }
  validates :scopes, length: { maximum: 300 }
  validates :expires_at, :connected_at, presence: true

  # Keeps the token from a sign-in (the OmniAuth `credentials` hash) for this person, replacing any older one. Returns the
  # credential, or nil when there is nothing worth keeping (no access token, a reported scope list without `address`, or an unusable
  # one), in which case the person's older credential is deleted too. Never raises for the data it is given; a database failure is
  # the caller's to rescue (sign-in must not break).
  def self.capture!(user, credentials, now: Time.current)
    token = credentials_value(credentials, :token)
    scopes = credentials_value(credentials, :scope).to_s.squish
    unless token.is_a?(String) && token.present? && (scopes.blank? || scopes.split.include?(REQUIRED_SCOPE))
      # This sign-in grants nothing worth keeping, and it replaces the last one: an older token must not outlive the grant it came from.
      where(user_id: user.id).delete_all
      return nil
    end

    expires_in = credentials_value(credentials, :expires_in).to_i
    lifetime = expires_in.positive? ? [ expires_in.seconds, MAX_LIFETIME ].min : MAX_LIFETIME
    transaction(requires_new: true) do
      credential = find_or_initialize_by(user_id: user.id)
      credential.assign_attributes(access_token: token, scopes: scopes.slice(0, 300), expires_at: now + lifetime, connected_at: now,
                                   last_used_at: nil, needs_reauth: false)
      next credential if credential.save

      where(user_id: user.id).delete_all # unusable (a token far too long): the older one goes too, as above
      nil
    end
  end

  def self.credentials_value(credentials, key)
    return nil unless credentials.respond_to?(:[])

    credentials[key] || credentials[key.to_s]
  rescue StandardError
    nil
  end
  private_class_method :credentials_value

  # as_json / to_json go through here: the token is never part of a serialised record, whoever ends up rendering one.
  def serializable_hash(options = nil) = super.except("access_token")

  # The tokens held for these people that can still be read, for the caller to revoke at Hack Club Auth. Read only: the rows are
  # handled by the caller (Hca::Credentials.sign_out) or deleted by the database with the person.
  def self.tokens_for(user_ids)
    where(user_id: user_ids).to_a.filter_map(&:token_or_nil)
  end

  # The token, or nil when it cannot be decrypted (a rotated key, damaged data): such a row is of no use to anybody.
  def token_or_nil
    access_token.presence
  rescue ActiveRecord::Encryption::Errors::Base
    nil
  end

  # No longer usable for a lookup: marked for sign-in again (signed out), or past its time. Such a row stays; it is just never used.
  def usable?(now: Time.current) = !needs_reauth? && expires_at > now

  def touch_used!(now: Time.current) = update_columns(last_used_at: now)
end
