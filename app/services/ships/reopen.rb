module Ships
  # Staff putting a ship that was SENT BACK (changes needed, or rejected) back in the review queue, because the decision was a mistake (the reviewer
  # missed something the player had really done). Under `ship.with_lock` with the status checked again. The ship goes back to `submitted` with its
  # decision wiped (reason, to-dos, reviewer, review date, `hours_spent`), so the normal review form shows and the normal approve/reject/changes flow
  # runs from scratch. A ship that kept its place in a defeated boss's damage (`boss_counted`) is a waiting ship again, which deals the same damage, so nothing
  # is counted twice and a later decision reads the boss afresh. The hours, boss and snapshot were frozen at submission and never change. Hackatime's AI and art figures are asked for again (Ships::AiCoding).
  #
  # What it does NOT do, so it refuses instead (Refused, with a sentence for the admin):
  # - an APPROVED ship: coins, quest payouts, streak days and a Unified row went out, and none of it is clawed back here;
  # - a ship whose project has another sent, approved or rejected ship: the player already shipped on, so the same hours would sit on two ships;
  # - a ship of the reviewer's own (the usual rule: nobody decides their own ship).
  # The notification the player got (changes needed / rejected) stays sent; nothing is sent about the reopening. A rejection also withdrew the project's
  # other open ships: those stay withdrawn.
  module Reopen
    class Refused < ArgumentError; end

    module_function

    def call(ship:, reviewer:, now: Time.current)
      raise Refused, "You can't put your own ship back in review." if ship.user_id == reviewer&.id

      reopened = false
      ship.with_lock do
        raise Refused, "Only a ship that was sent back for changes or rejected can go back to review." unless ship.sent_back?
        raise Refused, "The player has shipped on this project since, so the same hours would be on two ships." if later_ships?(ship)

        ship.update!(status: "submitted", rejection_reason: nil, review_todos: [], reviewer: nil, reviewed_at: nil, hours_spent: false, boss_counted: false,
                     claimed_by: nil, claimed_at: nil, review_draft: {}, review_draft_updated_at: nil, review_draft_updated_by_id: nil,
                     ai_coding_seconds: nil, art_seconds: nil, lapse_seconds: nil)
        reopened = true
      end
      reopened
    end

    # Another ship on the project that holds hours (waiting, approved or rejected), or a changes-needed one whose hours were spent.
    def later_ships?(ship)
      Ship.where(project_id: ship.project_id).where.not(id: ship.id).where(status: %w[submitted approved rejected]).exists?
    end
  end
end
