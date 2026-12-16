module YswsImport
  # Terra's milestone bonus: a person on Terra's own list (YswsParticipant, loaded by staff at /admin/terra) gets `coins` once, when their APPROVED hours here
  # reach `hours`. Tunables in config/game.yml under `terra:` (milestone_bonus_coins, milestone_hours). Who counts as having done Terra is the list and nothing else:
  # a ysws_participants row for "terra" whose digest is the digest of the person's sign-in email (YswsParticipant.digest; the list holds no readable email). Until a list is loaded nobody
  # qualifies and nothing is paid. Nothing here reaches the network.
  #
  #   Milestone.listed?(user)          # on Terra's list?
  #   Milestone::Pay.call(user)        # pays them if they have reached the line, once (Triggers and PayPending call it)
  #   Milestone::Status.for(user)      # what a screen needs: nil, or { coins:, hours_needed:, hours_done:, paid: }
  #
  # Modeled on Teams (Triggers, PayPending, PayShip): see each file. The ledger row is kind `ysws_milestone`, key `ysws_milestone:terra:<user id>`.
  module Milestone
    PROGRAM = "terra".freeze
    KIND = "ysws_milestone".freeze

    Config = Data.define(:coins, :hours) do
      def self.current
        @current ||= begin
          raw = Rails.application.config_for(:game).fetch(:terra)
          new(coins: whole(raw.fetch(:milestone_bonus_coins), "milestone_bonus_coins"), hours: whole(raw.fetch(:milestone_hours), "milestone_hours"))
        end
      end

      def self.reset! = @current = nil

      def self.whole(value, name)
        raise ArgumentError, "game.yml: terra.#{name} must be a positive whole number" unless value.is_a?(Integer) && value.positive?

        value
      end

      def seconds = hours * 3600
    end

    module_function

    def config = Config.current

    # Whether the bonus may be paid or spoken of: its own flag AND the whole Terra path (a dark Terra says and pays nothing).
    def live? = Features.enabled?(:terra_path) && Features.enabled?(:terra_bonus)

    # The one ledger key per person, ever.
    def key(user) = "#{KIND}:#{PROGRAM}:#{user.id}"

    # Whether the person is on Terra's list (the eligibility question).
    def listed?(user) = YswsParticipant.listed?(PROGRAM, user.email)

    def paid?(user) = CoinTransaction.exists?(user_id: user.id, idempotency_key: key(user))

    def paid_count = CoinTransaction.where(kind: KIND).count

    # The person's approved seconds here: the ships staff approved, summed.
    def approved_seconds(user) = ::Ship.where(user_id: user.id, status: "approved").sum(:approved_seconds).to_i

    # People who have reached the line and have no ledger row yet, listed or not: the scan keeps those on Terra's list (a digest cannot be matched in SQL).
    def candidates
      key_sql = "#{KIND}:#{PROGRAM}:"
      User.where("(SELECT COALESCE(SUM(s.approved_seconds), 0) FROM ships s WHERE s.user_id = users.id AND s.status = 'approved') >= ?", config.seconds)
          .where("NOT EXISTS (SELECT 1 FROM coin_transactions ct WHERE ct.user_id = users.id AND ct.idempotency_key = ? || users.id::text)", key_sql)
    end
  end
end
