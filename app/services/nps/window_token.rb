module Nps
  # The prompt window of the in-app form, signed: the hidden `window` field of the Orpheus dialog. It says "this person was shown the
  # prompt for this window", so a form left open across an answer (another tab, a retry) can never answer a later window, and a made-up
  # or tampered value is refused. Bound to the person (their id is inside), purpose-scoped, good for one hour, made at render time and
  # never stored. The public Slack link has its own token (Nps::Token).
  module WindowToken
    PURPOSE = "nps_window".freeze
    SALT = "battletown nps window v1".freeze
    TTL = 1.hour

    module_function

    def generate(user, window_date, now: Time.current)
      verifier.generate({ "u" => user.id, "w" => window_date.iso8601 }, purpose: PURPOSE, expires_at: now + TTL)
    end

    # The window Date, or nil for anything that is not a valid, unexpired value made for this person.
    def parse(user, token)
      return nil unless token.is_a?(String) && token.length.between?(20, 400)

      payload = verifier.verified(token, purpose: PURPOSE)
      return nil unless payload.is_a?(Hash) && payload["u"] == user.id && payload["w"].is_a?(String)

      Date.iso8601(payload["w"])
    rescue ArgumentError, ActiveSupport::MessageVerifier::InvalidSignature, ActiveSupport::MessageEncryptor::InvalidMessage
      nil
    end

    def verifier
      ActiveSupport::MessageVerifier.new(Rails.application.key_generator.generate_key(SALT), digest: "SHA256", serializer: JSON, url_safe: true)
    end
    private_class_method :verifier
  end
end
