module Ships
  module Warnings
    # "This project may already be paid for by another program." Two sources, either one warns:
    #   - UnifiedYsws::DoubleClaim, the Unified YSWS DB (read only): a record from another program tied to this ship (same code URL, playable link, or the same
    #     person naming one of its Hackatime projects) that could include its time. It only knows what another program has approved and synced.
    #   - Cupid's own game page (Ships::Warnings::Cupid), for a playable link on cupid.hackclub.com: `listed` (submitted there) or approved hours.
    # :unchecked when neither could be asked, or there was nothing to ask Cupid and the Unified lookup could not run.
    class DoubleDip
      def self.call(context) = new(context).result

      def initialize(context)
        @context = context
      end

      def result
        verdict = safely { @context.double_claim&.call }
        cupid = safely { @context.cupid&.call }
        cupid = cupid["game"] if cupid.is_a?(Hash) && cupid["game"].is_a?(Hash)
        # Flag `trim_shipped_elsewhere`: a record of another program is left out of the hours before they are shown (Ships::ShippedElsewhere), so it is neither a warning nor a block. Cupid stays.
        claims = verdict && !verdict.unchecked? && !Features.enabled?(:trim_shipped_elsewhere) ? verdict.possible : []
        cupid_hit = cupid.is_a?(Hash) && (cupid["listed"] == true || cupid["ships"].to_i.positive? || cupid["approvedHours"].to_f.positive?)
        if claims.any? || cupid_hit
          programs = claims.flat_map(&:programs).uniq
          programs << "Cupid" if cupid_hit && programs.none? { |program| program.to_s.casecmp?("cupid") }
          # `current` is the evidence that blocks a ship: a record from another program that could include this window's time (the check dates it against the window), or a
          # Cupid ship that is still listed (waiting or approved there NOW). Cupid's page is today's answer with no history, so approved hours on a game no longer listed prove
          # nothing about this window: that is still a warning, never a block (Ships::Warnings::Live.blocking?).
          current = claims.any? || cupid["listed"] == true
          return Warnings.warn("double_dip", programs: programs, unified_records: claims.size, cupid: cupid_hit, current: current)
        end

        checked = (verdict && !verdict.unchecked?) || cupid.is_a?(Hash)
        checked ? Warnings.ok("double_dip", unified: !!(verdict && !verdict.unchecked?), cupid: cupid.is_a?(Hash)) : Warnings.unchecked("double_dip", "no lookup could run")
      end

      private

      def safely
        yield
      rescue StandardError
        nil
      end
    end
  end
end
