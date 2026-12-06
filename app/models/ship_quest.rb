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

  scope :confirmed, -> { where.not(confirmed_at: nil) }
  scope :unconfirmed, -> { where(confirmed_at: nil) }

  def confirmed? = confirmed_at.present?
end
