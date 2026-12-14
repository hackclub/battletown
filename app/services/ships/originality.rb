module Ships
  # The automatic "is this original?" check: nothing a reviewer should have to judge unless it is flagged. Signals, each with its evidence line:
  #
  #   another player's ship (waiting or approved) with the same code URL, or the same demo URL (this app's own table)
  #   GitHub says the repository is a fork, a template, or was made from a template (Ships::RepoActivity's `info`)
  #   the Unified YSWS DB already has the code URL from another program (the read-only lookup Save Point's duplicate check makes; skipped quietly when
  #   the lookup is not configured or fails, and said so). Handbook rule ("Duplicate and Updated Submissions"): an updated project may be submitted to
  #   another program, approving only the hours of the new work; the same work and hours twice is forbidden. Battletown counts only Hackatime time
  #   inside the ship's own window, so for each such row:
  #     the same person (emails equal, case-insensitive) and approved strictly before the ship's first counted day: a continued project, a NOTE only
  #     the same person, approved on or after that day or with no readable date: a FLAG for the reviewer to check the hours do not cover the same work
  #     a different person, or a person who cannot be matched (no email on either side): a FLAG, as before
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
        unified.each { |entry| unified_entry(ship, entry, flags, notes) }
      end
      { status: flags.any? ? "flagged" : "clear", flags: flags, notes: notes }
    end

    # One Unified row of another program: a continued-project note, a reviewer flag, or the plain duplicate flag. No email goes into any text.
    def unified_entry(ship, entry, flags, notes)
      program = entry.program_names.presence&.join(", ") || "another program"
      first_day = ship.window_start_date
      unless UnifiedYsws::Lookup.same_email?(entry.email, ship.user&.email)
        flags << "The Unified YSWS DB already has this code URL: #{program}#{" (#{entry.approved_at})" if entry.approved_at}"
        return
      end
      approved = approval_date(entry.approved_at)
      if approved && approved < first_day
        hours = entry.hours ? ", #{entry.hours.round(1).to_s.delete_suffix('.0')} h" : ""
        notes << "Continued project: already in the Unified YSWS DB from #{program} (approved #{entry.approved_at}#{hours}). " \
                 "This ship counts only #{first_day} to #{ship.window_end_date}, after that record."
      else
        dated = approved ? "was approved #{entry.approved_at}, on or after" : "has no readable approval date, so it may not come before"
        flags << "This person's #{program} record for this code URL #{dated} this ship's first day (#{first_day}): check its hours do not cover the same work"
      end
    end

    def approval_date(text)
      Date.iso8601(text.to_s)
    rescue Date::Error
      nil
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

      UnifiedYsws::Lookup.new(Airtable::Client.new(config: config).find_by_code_url(key), ship: ship, key: key, email: ship.user&.email, config: config).others
    rescue StandardError
      nil
    end
  end
end
