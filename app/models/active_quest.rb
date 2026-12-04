# A quest a player set active on the dashboard ("Set active"): preselected on their next ship, where they can still untick it. It carries no
# bonus of its own. Saving a ship with the quest ticked turns it into a ShipQuest (Quests::Attach) and this row is dropped; a reviewer confirms the
# ShipQuest. At most `quests.max_per_ship` can be active at once, the same cap as a ship.
class ActiveQuest < ApplicationRecord
  belongs_to :user
  belongs_to :quest

  validates :quest_id, uniqueness: { scope: :user_id }
end
