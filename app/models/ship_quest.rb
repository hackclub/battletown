# A quest a player attached to one of their ships. It pays nothing until a reviewer confirms it at approval (`confirmed_at`); a confirmed one
# is linked to the ledger row that paid it (`coin_transaction`). A quest is confirmed once per person (a partial unique index), however many
# ships carry it. Rows go with the ship, the quest or the user (ON DELETE CASCADE in the database).
class ShipQuest < ApplicationRecord
  belongs_to :ship
  belongs_to :quest
  belongs_to :user
  belongs_to :coin_transaction, optional: true

  # What the player says they did for this quest (asked on the ship form, read by the reviewer).
  NOTE_MAX = 300
  validates :note, length: { maximum: NOTE_MAX }
  # One quest per difficulty on a ship (Quests::Attach keeps one per tier before it saves). Checked when a row is made, so confirming a row of a ship
  # that carried two of one tier before the rule (Quests::Bonus pays only one of them) still works.
  validate :one_per_difficulty, on: :create

  scope :confirmed, -> { where.not(confirmed_at: nil) }
  scope :unconfirmed, -> { where(confirmed_at: nil) }

  def confirmed? = confirmed_at.present?

  private

  def one_per_difficulty
    return if quest.nil? || ship_id.nil?

    others = ShipQuest.where(ship_id: ship_id).where.not(id: id).joins(:quest).where(quests: { difficulty: quest.difficulty })
    errors.add(:quest, "is the same difficulty as another quest on this ship") if others.exists?
  end
end
