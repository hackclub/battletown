module MerchTrack
  # Claims an event week's item: creates the MerchClaim (status requested). Needs the flag on, an item on the track for
  # that week, `earned?`, a verified identity and (when configured) an approved ship; see MerchTrack::Eligibility.
  #
  # Idempotent per person and week: claiming again returns the existing claim (`created` false) whatever its status,
  # so a double click, a reload or two tabs make exactly one row (the person's row lock serialises them, and the unique
  # index on (user_id, week_starts_on) backs it up). Nothing about an address is stored: the team messages the person on Slack.
  class Claim
    Result = Data.define(:claim, :created)

    def self.call(...) = new(...).call

    def initialize(user:, week:, now: Time.current, config: Config.current)
      @user = user
      @week = week
      @now = now
      @config = config
    end

    def call
      raise Unavailable unless Features.enabled?(:merch_track)

      item = Track.item_for(@week, config: @config) or raise NoReward
      check_simulation! # before the claim's transaction, so a former staff member's removal stays even if the claim is then refused
      settle
      @user.with_lock do
        existing = MerchClaim.find_by(user_id: @user.id, week_starts_on: @week.starts_on)
        next Result.new(claim: existing, created: false) if existing

        check_simulation! # again under the row lock, which simulated time is added under too: none can arrive between the check and the claim
        check_rules!
        claim = MerchClaim.create!(user: @user, week_starts_on: @week.starts_on, item_key: item.key, item_name: item.name, status: "requested", claimed_at: @now)
        Result.new(claim: claim, created: true)
      end
    rescue ActiveRecord::RecordNotUnique
      Result.new(claim: MerchClaim.find_by!(user_id: @user.id, week_starts_on: @week.starts_on), created: false)
    end

    private

    def check_rules!
      case Eligibility.blocker(@user, Progress.for(@user, @week, now: @now, config: @config), config: @config)
      when :not_earned then raise NotEarned
      when :not_verified then raise NotVerified
      when :not_eligible then raise NotEligible
      when :needs_recheck then raise NeedsRecheck
      when :needs_ship then raise NeedsShip
      end
    end

    # Staff with simulated time on the account wait for the reset (someone no longer staff has the leftover rows taken out first, which
    # re-settles their days from the real ledger), and no day of the claimed week may still carry simulated time (StaffSimulation).
    def check_simulation!
      raise SimulatedTime if StaffSimulation.blocks?(@user, trigger: "merch_claim")
      raise SimulatedTime if StaffSimulation.simulated_on?(@user, @week.starts_on..@week.ends_on)
    end

    # A day that has just closed may not be settled yet; settling is idempotent and never lets a failure block the claim
    # (an unsettled day simply stays pending). Only the error class is logged.
    def settle
      Game::Settle.call(@user, through: @now)
    rescue StandardError => error
      Rails.logger.error("merch claim settle failed error=#{error.class}")
    end
  end
end
