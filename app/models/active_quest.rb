# A quest a player set active on the dashboard ("Set active"): preselected on their next ship, where they can still untick it. It carries no
# bonus of its own. Saving a ship with the quest ticked turns it into a ShipQuest (Quests::Attach) and this row is dropped; a reviewer confirms the
# ShipQuest. At most `quests.max_per_ship` can be active at once, the same cap as a ship.
class ActiveQuest < ApplicationRecord
  belongs_to :user
  belongs_to :quest

  validates :quest_id, uniqueness: { scope: :user_id }
  # One active quest per difficulty (Quests::Board#activate replaces the old one before it saves the new).
  validate :one_per_difficulty

  private

  def one_per_difficulty
    return if quest.nil?

    others = ActiveQuest.where(user_id: user_id).where.not(id: id).joins(:quest).where(quests: { difficulty: quest.difficulty })
    errors.add(:quest, "is the same difficulty as another active quest") if others.exists?
  end
end
