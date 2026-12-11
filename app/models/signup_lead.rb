# An email typed into the landing page's sign-up box before the person has an account. Stored so we can later follow up with people who drop off; nothing
# is sent from here. One row per address (lower case). Finishing sign-in marks it converted (mark_converted).
class SignupLead < ApplicationRecord
  belongs_to :user, optional: true

  EMAIL_FORMAT = URI::MailTo::EMAIL_REGEXP
  MAX_LENGTH = 254

  validates :email, presence: true, length: { maximum: MAX_LENGTH }, format: { with: EMAIL_FORMAT }, uniqueness: true

  # The address as stored and as sent to Hack Club Auth as login_hint: trimmed, lower case. nil when it is not a plausible email.
  def self.clean(raw)
    email = raw.to_s.strip.downcase
    email if email.present? && email.length <= MAX_LENGTH && email.match?(EMAIL_FORMAT) && email.split("@").last.include?(".")
  end

  # Records (or refreshes) the lead. Returns the lead, or nil when the address is not a valid email.
  def self.capture(raw, source: "landing_hero")
    email = clean(raw) or return nil
    now = Time.current
    lead = find_or_initialize_by(email: email)
    lead.source = source if lead.new_record?
    lead.first_seen_at ||= now
    lead.last_seen_at = now
    lead.save!
    lead
  rescue ActiveRecord::RecordNotUnique
    retry
  end

  # Marks every lead with one of these addresses converted by this user. Never raises into the sign-in.
  def self.mark_converted(user, *emails)
    addresses = [ user.email, *emails ].filter_map { |e| clean(e) }.uniq
    return if addresses.empty?

    where(email: addresses, converted_at: nil).update_all(converted_at: Time.current, user_id: user.id, updated_at: Time.current)
  rescue StandardError => e
    Rails.logger.warn("Signup lead conversion skipped: #{e.class}")
  end

  # The omniauth setup for the Hack Club provider: prefill Hack Club Auth's email box (its normal /oauth/authorize takes login_hint) with an explicit login_hint
  # param or the address typed into the landing box, only when it is a plausible email. Never logged.
  def self.apply_login_hint(env)
    session = env["rack.session"]
    hint = clean(Rack::Request.new(env).params["login_hint"]) || clean(session && (session[:signup_email] || session["signup_email"]))
    env["omniauth.strategy"].options.extra_authorize_params = { login_hint: hint } if hint
  end
end
