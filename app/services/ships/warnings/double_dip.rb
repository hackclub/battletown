module Ships
  module Warnings
    # "This project may already be paid for by another program." Two sources, either one warns (only a game LISTED on Cupid blocks; see `result`):
    #   - UnifiedYsws::DoubleClaim, the Unified YSWS DB (read only): a record from another program tied to this ship (same code URL, playable link, or the same
    #     person naming one of its Hackatime projects) that could include its time. It only knows what another program has approved and synced.
    #   - Cupid's own game page (Ships::Warnings::Cupid), for a playable link on cupid.hackclub.com: `listed` (submitted there) or approved hours.
    # :unchecked when neither could be asked, or there was nothing to ask Cupid and the Unified lookup could not run.
    class DoubleDip
      def self.call(context) = new(context).result

      def initialize(context)
        @context = context
      end

      LINK_TIES = %w[code_url playable_url].freeze

      # Which kind of tie it is (facts[:kind]):
      #   "cupid_listed"  the game is listed on Cupid right now (the only kind that BLOCKS a ship)
      #   "link"          the same code URL or playable link as a record from another program. `approved` says whether that record has an approval date (not in the future): then
      #                   Ships::DoubleClaimFloor cuts this project's time to what came after it (when its flag is on), so it is a note. `program`, `programs` and `approved_on` (ISO date) come from the record.
      #   "name"          the same person, and a record whose text names one of the Hackatime projects: nothing is cut, the reviewer checks the dates (Ships::ApprovalBlockers double_claim)
      #   "cupid_hours"   Cupid's page is no longer listed but shows approved hours: a warning, the reviewer checks
      def result
        verdict = safely { @context.double_claim&.call }
        cupid = safely { @context.cupid&.call }
        cupid = cupid["game"] if cupid.is_a?(Hash) && cupid["game"].is_a?(Hash)
        claims = verdict && !verdict.unchecked? ? verdict.possible : []
        listed = cupid.is_a?(Hash) && cupid["listed"] == true
        cupid_hit = cupid.is_a?(Hash) && (listed || cupid["ships"].to_i.positive? || cupid["approvedHours"].to_f.positive?)
        if claims.any? || cupid_hit
          programs = claims.flat_map(&:programs).uniq
          programs << "Cupid" if cupid_hit && programs.none? { |program| program.to_s.casecmp?("cupid") }
          facts = { programs: programs, unified_records: claims.size, cupid: cupid_hit }.merge(kind_facts(claims, listed))
          return Warnings.warn("double_dip", **facts)
        end

        checked = (verdict && !verdict.unchecked?) || cupid.is_a?(Hash)
        checked ? Warnings.ok("double_dip", unified: !!(verdict && !verdict.unchecked?), cupid: cupid.is_a?(Hash)) : Warnings.unchecked("double_dip", "no lookup could run")
      end

      private

      def kind_facts(claims, listed)
        return { kind: "cupid_listed", approved: false, program: "Cupid", approved_on: nil } if listed

        links = claims.select { |claim| (claim.kinds & LINK_TIES).any? }
        if links.any?
          dated = links.filter_map { |claim| (date = approved_date(claim)) && [ date, claim ] }.max_by(&:first)
          return { kind: "link", approved: true, program: dated.last.program, approved_on: dated.first.iso8601 } if dated

          return { kind: "link", approved: false, program: links.first.program, approved_on: nil }
        end
        return { kind: "name", approved: false, program: claims.first.program, approved_on: nil } if claims.any?

        { kind: "cupid_hours", approved: false, program: "Cupid", approved_on: nil }
      end

      # The record's approval date when it counted hours already: a date, not in the future (the same rule as Ships::DoubleClaimFloor.cutoff_date, which this matches).
      def approved_date(claim)
        date = UnifiedYsws::Row.parse_date(claim.approved_at)
        date if date && date <= Date.current
      end

      def safely
        yield
      rescue StandardError
        nil
      end
    end
  end
end
