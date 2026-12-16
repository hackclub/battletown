module Ships
  # Hard gates on approving a ship (after Save Point's approval_blockers). The checklist itself advises; these stop an approval until each is lifted
  # with a typed reason (`overrides`, by key), kept on the ship and in the audit trail.
  #
  #   duplicate                another player's waiting or approved ship has the same code URL (the same repository, however it is spelled)
  #   double_claim             the Unified YSWS DB has a record from another program that is tied to this ship (same code URL, same playable link, or
  #                            the same person naming one of its Hackatime projects) and could include its time: approved on or after the window began
  #                            (UnifiedYsws::DoubleClaim). The same time may already be paid for. The reason typed here goes to Unified in the row's
  #                            duplicate justification (UnifiedYsws::Row).
  #   double_claim_held        (not overridable) a double-claim cutoff left this ship nothing and a live change says it waits for the reviewer: they send it back or
  #                            Undo the cutoff first (Ships::DoubleClaimFloor); approving would pay the hours the cutoff took out
  #   double_claim_unchecked   that search could not run (no token, Airtable down or slow): nothing is known, so a person says why to go ahead
  #
  # Not built because Battletown has no data for it yet: Hackatime's trust level (red cannot be approved at all). Add it here as a Blocker when its source exists.
  #
  # A blocker may carry `links` (label, url pairs the review page shows under its message), here the Airtable record of each possible double claim.
  module ApprovalBlockers
    Blocker = Data.define(:key, :message, :overridable, :links) do
      def initialize(key:, message:, overridable:, links: [])
        super
      end
    end
    REASON_MAX = 200
    HELD_MESSAGE = "A cutoff left this ship none of its hours. Send it back or undo the cutoff before approving.".freeze
    UNCHECKED_MESSAGE = "The Unified YSWS DB could not be checked for an earlier claim on this work. Try again, or type a reason to approve anyway.".freeze

    module_function

    def call(ship)
      list = []
      list << Blocker.new("double_claim_held", HELD_MESSAGE, false) if held_for_cutoff?(ship)
      list << Blocker.new("duplicate", "Another player's ship has the same code URL (#{duplicate_ids(ship).size} found), so this may be one project shipped twice.", true) if duplicate_ids(ship).any?
      list.concat(double_claim(ship))
    end

    # What the audit row for typed reasons holds (action `ship_approval_overridden`): one reason_<key> per reason, plus the ship id. Written by the approve
    # request and by Admin::UnifiedController#send_with_reason, so both rows read the same.
    def audit_metadata(ship) = ship.approval_overrides.transform_keys { |key| "reason_#{key}" }.merge(ship_id: ship.id)

    # A live change says a cutoff took all of this waiting ship's hours and it is held for the reviewer. Read whatever the flag says (table-guarded).
    def held_for_cutoff?(ship)
      HackatimeNameFloor.table_ready? && ShipCutoffChange.live.where(ship_id: ship.id, outcome: "empty_pending").exists?
    end

    # Only production holds the token, so only there is "no token" a fault worth stopping an approval for.
    def enforce_without_token? = Rails.env.production?

    # The Unified YSWS DB's possible double claims for the ship (UnifiedYsws::DoubleClaim: one cached search), or the unchecked blocker when it could not be read.
    def double_claim(ship)
      verdict = UnifiedYsws::DoubleClaim.check(ship)
      if verdict.unchecked?
        # No token is how a local or preview server always looks: it blocks only in production. Every other reason (a timeout, an Airtable error) blocks everywhere.
        return [] if verdict.reason == "no_token" && !enforce_without_token?

        return [ Blocker.new("double_claim_unchecked", UNCHECKED_MESSAGE, true) ]
      end

      claims = verdict.possible
      return [] if claims.empty?

      config = Airtable::UnifiedLookupConfig.current
      [ Blocker.new("double_claim", claims.map { |claim| claim.sentence(ship.window_start_date) }.join(" "), true,
                    claims.map { |claim| [ "#{claim.program} record in Airtable", claim.link(config) ] }) ]
    end

    # Raises Ships::Approve::Invalid (with a message for the reviewer) unless every blocker on the ship has been lifted by a typed reason.
    def check!(ship, overrides)
      standing = unlifted(call(ship), overrides)
      return unless standing

      raise Ships::Approve::Invalid, standing.overridable ? "#{standing.message} Type a reason to approve anyway." : standing.message
    end

    # The reasons that lift the blockers in `list`, or the first blocker left standing (nil when all are lifted).
    def unlifted(list, overrides)
      given = overrides.to_h.transform_keys(&:to_s)
      list.find { |blocker| !blocker.overridable || given[blocker.key].to_s.squish.empty? }
    end

    def reasons(list, overrides)
      given = overrides.to_h.transform_keys(&:to_s)
      list.to_h { |blocker| [ blocker.key, given[blocker.key].to_s.squish.first(REASON_MAX) ] }.compact_blank
    end

    # A value sent as a bound `repo_url` attribute, so the request log shows it filtered (a literal in the SQL would put the repository in the log).
    def bound(value) = Arel::Nodes::BindParam.new(ActiveRecord::Relation::QueryAttribute.new("repo_url", value, ActiveRecord::Type::String.new))

    def duplicate_ids(ship)
      key = UnifiedYsws::CodeUrl.key(ship.repo_url)
      return [] unless key

      path = key.split("/", 2).last
      Ship.where.not(user_id: ship.user_id).where(status: %w[submitted approved])
          .where(Ship.arel_table[:repo_url].lower.matches(bound("%#{Ship.sanitize_sql_like(path)}%")))
          .pluck(:id, :repo_url).filter_map { |id, url| id if UnifiedYsws::CodeUrl.key(url) == key }
    end
  end
end
