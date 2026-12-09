module Ships
  # The automatic "is this original?" check: nothing a reviewer should have to judge unless it is flagged. Signals, each with its evidence line:
  #
  #   another player's ship (waiting or approved) with the same code URL, or the same demo URL (this app's own table)
  #   GitHub says the repository is a fork, a template, or was made from a template (Ships::RepoActivity's `info`)
  #   the Unified YSWS DB already has the code URL from another program (the read-only lookup Save Point's duplicate check makes; skipped quietly when
  #   the lookup is not configured or fails, and said so)
  #
  # Result: status "flagged" (something found: the page answers No for the reviewer, who can change it), "clear" (nothing found) and `notes` (what was
  # checked and what could not be). The Unified rows are read, shown (program, date, hours) and forgotten: nothing here is stored or logged.
  module Originality
    module_function

    def call(ship, info: {}, lookup: nil)
      flags = []
      notes = []
      same_code = ApprovalBlockers.duplicate_ids(ship).size
      flags << "#{same_code} other player's ship#{'s' if same_code > 1} on the same code URL" if same_code.positive?
      same_demo = demo_duplicates(ship)
      flags << "#{same_demo} other player's ship#{'s' if same_demo > 1} with the same demo URL" if same_demo.positive?
      flags << "GitHub says this repository is a fork of #{info[:parent] || 'another repository'}" if info[:fork]
      flags << "GitHub says this repository is a template" if info[:template]
      flags << "GitHub says this repository was made from the template #{info[:from_template]}" if info[:from_template]
      notes << "GitHub's fork and template flags were not available" if info.blank? && Projects::RepoUrl.github?(ship.repo_url)
      unified = unified_others(ship, lookup)
      if unified.nil?
        notes << "The Unified YSWS DB was not checked"
      else
        flags.concat(unified.map { |entry| "The Unified YSWS DB already has this code URL: #{entry.program_names.presence&.join(', ') || 'another program'}#{" (#{entry.approved_at})" if entry.approved_at}" })
      end
      { status: flags.any? ? "flagged" : "clear", flags: flags, notes: notes }
    end

    def demo_duplicates(ship)
      return 0 if ship.demo_url.blank?

      Ship.where.not(user_id: ship.user_id).where(status: %w[submitted approved]).where(demo_url: ship.demo_url).count
    end

    # The other programs' rows for this code URL, or nil when the lookup is not set up or failed.
    def unified_others(ship, lookup)
      return lookup.call(ship) if lookup

      config = Airtable::UnifiedLookupConfig.current
      key = UnifiedYsws::CodeUrl.key(ship.repo_url)
      return nil if !Airtable::Client.token? || key.nil? || config.base_id.blank? || config.table_id.blank?

      UnifiedYsws::Lookup.new(Airtable::Client.new(config: config).find_by_code_url(key), ship: ship, key: key, email: nil, config: config).others
    rescue StandardError
      nil
    end
  end
end
