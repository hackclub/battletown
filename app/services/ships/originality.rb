module Ships
  # The automatic "is this original?" check: nothing a reviewer should have to judge unless it is flagged. Signals, each with its evidence line:
  #
  #   another player's ship (waiting or approved) with the same code URL, or the same demo URL (this app's own table)
  #   GitHub says the repository is a fork, a template, or was made from a template (Ships::RepoActivity's `info`)
  #   the Unified YSWS DB already has the code URL or the playable link from another program, or has a record of the same person that names one of the
  #   ship's Hackatime projects and could include its time (UnifiedYsws::DoubleClaim, the same one search the approval blocker `double_claim` uses; said
  #   so when it could not be read)
  #
  # Result: status "flagged" (something found: the page answers No for the reviewer, who can change it), "clear" (nothing found) and `notes` (what was
  # checked and what could not be; and, for information only, how many other records of the same player were approved in other programs since the
  # ship's window began). The Unified rows are read, shown (program, date, hours, which tie matched) and forgotten: nothing here is stored or logged.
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
      verdict = unified_verdict(ship, lookup)
      if verdict.nil? || verdict.unchecked?
        notes << "The Unified YSWS DB was not checked"
      else
        unified_claims(ship, verdict, flags, notes)
        notes << verdict.more_note if verdict.more_note
        notes << "This player also had #{verdict.recent} #{'record'.pluralize(verdict.recent)} approved in other programs since this ship's window began (#{UnifiedYsws::Row.us_date(ship.window_start_date)})" if verdict.recent.positive?
      end
      { status: flags.any? ? "flagged" : "clear", flags: flags, notes: notes }
    end

    # One line per record from another program that is tied to the ship by its code URL or playable link, or that could be a double claim.
    # A record of the SAME person approved before this ship's window began (not `possible`) is a continued project, which Hack Club allows when the hours
    # are new: a note, never a flag. Another person's earlier record of the same code URL or link is still a flag.
    def unified_claims(ship, verdict, flags, notes)
      verdict.claims.each do |claim|
        where = "#{claim.program}#{" (#{claim.approved_at})" if claim.approved_at}"
        if claim.possible
          flags << "The Unified YSWS DB has a possible double claim: #{claim.sentence(ship.window_start_date).delete_suffix(".")}"
        elsif claim.kinds.any? { |kind| %w[code_url playable_url].include?(kind) }
          if claim.same_person
            notes << continued_note(ship, claim)
          else
            flags << (claim.kinds.include?("code_url") ? "The Unified YSWS DB already has this code URL: #{where}" : "The Unified YSWS DB already has this playable link: #{where}")
          end
        end
      end
    end

    def continued_note(ship, claim)
      dated = claim.approved_at ? "approved #{claim.approved_at}" : "added #{claim.created_at}"
      hours = claim.hours ? ", #{claim.hours.round(1).to_s.delete_suffix('.0')} h" : ""
      "Continued project: already in the Unified YSWS DB from #{claim.program} (#{dated}#{hours}). " \
        "This ship counts only #{ship.window_start_date} to #{ship.window_end_date}, after that record"
    end

    def demo_duplicates(ship)
      return 0 if ship.demo_url.blank?

      Ship.where.not(user_id: ship.user_id).where(status: %w[submitted approved]).where(demo_url: ship.demo_url).count
    end

    # The Unified check's Verdict (UnifiedYsws::DoubleClaim, cached for a few minutes), or nil when `lookup` (a callable that tests give) says it was not made.
    def unified_verdict(ship, lookup)
      return lookup.call(ship) if lookup

      UnifiedYsws::DoubleClaim.check(ship)
    end
  end
end
