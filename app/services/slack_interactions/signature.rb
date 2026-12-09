module SlackInteractions
  # Checks Slack's request signature (https://api.slack.com/authentication/verifying-requests-from-slack): header X-Slack-Signature is
  # "v0=" + HMAC-SHA256(signing secret, "v0:<X-Slack-Request-Timestamp>:<raw body>"), as hex. A request older (or newer) than five minutes is
  # refused, so a captured request cannot be replayed later. The secret never leaves this object and is not part of any error.
  class Signature
    MAX_AGE = 5.minutes
    VERSION = "v0".freeze

    def initialize(secret, now: Time.current)
      @secret = secret.to_s
      @now = now
    end

    def valid?(timestamp:, signature:, body:)
      return false if @secret.empty? || timestamp.blank? || signature.blank?
      return false unless /\A\d{1,12}\z/.match?(timestamp.to_s)
      return false if (@now.to_i - timestamp.to_i).abs > MAX_AGE.to_i

      expected = "#{VERSION}=#{OpenSSL::HMAC.hexdigest('SHA256', @secret, "#{VERSION}:#{timestamp}:#{body}")}"
      ActiveSupport::SecurityUtils.secure_compare(expected, signature.to_s)
    end
  end
end
