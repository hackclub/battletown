module Quests
  # The quests that go with a player into the next ship of a project: those of its ships that were sent back (changes needed) or taken back
  # (withdrawn) that no reviewer counted. Every way onto the ship form brings them, past their window, until a ship sent afterwards answers them or
  # the player removes them. A removal is kept on the old ship's row (`carry_dropped_at`), so the quest does not come back.
  module Carry
    module_function

    # In the order they were attached. `from` is the ship the player chose to fix ("Fix and ship again"), included even if a later ship answered it.
    def ids(project, from: nil)
      rows(project).where(ship_id: unanswered(project).map(&:id) | Array(from&.id), carry_dropped_at: nil).order(:id).pluck(:quest_id).uniq
    end

    # Which of `quest_ids` were ever on a sent-back ship of the project, removed or not: what a form that already showed them may still tick.
    def among(project, quest_ids) = rows(project).where(quest_id: quest_ids).pluck(:quest_id).uniq

    # { quest id => what the player last wrote about it on a sent-back ship }
    def notes(project) = rows(project).where.not(note: nil).order(:id).pluck(:quest_id, :note).to_h

    # `offered` are the carried quests the form showed ticked: one that came back unticked was removed (for good, and it is no longer set
    # active either), one still ticked is not (the player may add it back before leaving the form).
    def record(ship:, offered:, wanted:, now: Time.current)
      offered = among(ship.project, offered)
      removed = offered - wanted
      rows(ship.project).where(quest_id: offered & wanted).update_all(carry_dropped_at: nil)
      return if removed.empty?

      rows(ship.project).where(quest_id: removed, carry_dropped_at: nil).update_all(carry_dropped_at: now)
      ActiveQuest.where(user_id: ship.user_id, quest_id: removed).delete_all
    end

    def rows(project)
      ShipQuest.unconfirmed.where(ship_id: sent_back(project).select(:id))
    end

    def sent_back(project) = Ship.where(project_id: project.id, status: %w[changes_needed withdrawn]).where.not(boss_id: nil)

    # A ship sent after the decision (or the withdrawal) answered it: a waiting ship sent before does not.
    def unanswered(project)
      sent = Ship.where(project_id: project.id).where.not(status: %w[draft withdrawn])
      sent_back(project).to_a.reject { |ship| sent.where.not(id: ship.id).exists?([ "submitted_at > ?", ship.reviewed_at || ship.updated_at ]) }
    end
  end
end
