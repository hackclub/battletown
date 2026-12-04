require "bigdecimal"

module Teams
  # Tunables from config/game.yml under `team:`. Read through `Teams::Config.current`; the percentage becomes basis points
  # (1 bp = 0.01%) once, here, so the maths that follows is integer only.
  Config = Data.define(:max_size, :bonus_bps, :leave_cooldown_seconds, :invite_ttl_seconds, :pay_pending_days,
                       :personal_invite_ttl_seconds, :request_ttl_seconds, :invites_per_hour, :open_requests_per_person, :invite_message) do
    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:team))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      new(
        max_size: integer(raw.fetch(:max_size), "team.max_size", 2..50),
        bonus_bps: bps(raw.fetch(:bonus_percent)),
        leave_cooldown_seconds: integer(raw.fetch(:leave_cooldown_hours), "team.leave_cooldown_hours", 0..24 * 365) * 3600,
        invite_ttl_seconds: integer(raw.fetch(:invite_ttl_hours), "team.invite_ttl_hours", 1..24 * 365) * 3600,
        pay_pending_days: integer(raw.fetch(:pay_pending_days), "team.pay_pending_days", 1..365),
        personal_invite_ttl_seconds: integer(raw.fetch(:personal_invite_ttl_days), "team.personal_invite_ttl_days", 1..365) * 86_400,
        request_ttl_seconds: integer(raw.fetch(:request_ttl_days), "team.request_ttl_days", 1..365) * 86_400,
        invites_per_hour: integer(raw.fetch(:invites_per_hour), "team.invites_per_hour", 1..1000),
        open_requests_per_person: integer(raw.fetch(:open_requests_per_person), "team.open_requests_per_person", 1..20),
        invite_message: raw.fetch(:invite_message).to_s.strip.presence || raise(ArgumentError, "game.yml: team.invite_message is empty")
      )
    end

    def self.integer(value, name, allowed)
      raise ArgumentError, "game.yml: #{name} must be a whole number from #{allowed.min} to #{allowed.max}" unless value.is_a?(Integer) && allowed.cover?(value)

      value
    end

    def self.bps(percent)
      scaled = BigDecimal(percent.to_s) * 100
      raise ArgumentError, "game.yml: team.bonus_percent needs at most two decimals and a value from 0 to 100" unless scaled == scaled.round && (0..10_000).cover?(scaled.to_i)

      scaled.to_i
    end
    private_class_method :integer, :bps
  end
end
