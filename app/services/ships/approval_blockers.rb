module Ships
  # Hard gates on approving a ship (after Save Point's approval_blockers). The checklist itself advises; these stop an approval until each is lifted
  # with a typed reason (`overrides`, by key), kept on the ship and in the audit trail.
  #
  #   duplicate   another player's waiting or approved ship has the same code URL (the same repository, however it is spelled)
  #
  # Not built because Battletown has no data for them yet: Hackatime's trust level (red cannot be approved at all) and an earlier record of the player in
  # the Unified YSWS DB (a "double-dip"). Add each here as a Blocker when its source exists.
  module ApprovalBlockers
    Blocker = Data.define(:key, :message, :overridable)
    REASON_MAX = 200

    module_function

    def call(ship)
      list = []
      list << Blocker.new("duplicate", "Another player's ship has the same code URL (#{duplicate_ids(ship).size} found), so this may be one project shipped twice.", true) if duplicate_ids(ship).any?
      list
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
