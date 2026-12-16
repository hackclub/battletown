# Coins an approved ship earned while its boss was still alive, held until that boss ends (Coins::Hold). It is the ledger row that will be written
# later, with the same kind, amount, reference, note, creator and idempotency key. While `released_at` is NULL the coins are not in the ledger, not in the
# balance and not spendable. Releasing writes the real row (`coin_transaction`) and stamps `released_at`. A hold is never edited otherwise and goes
# with its ship or user (ON DELETE CASCADE), which cancels it.
class CoinHold < ApplicationRecord
  KINDS = %w[ship_approval streak_bonus quest_reward team_bonus].freeze

  belongs_to :user
  belongs_to :ship
  belongs_to :boss
  belongs_to :ship_quest, optional: true
  belongs_to :coin_transaction, optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :amount, numericality: { only_integer: true, greater_than: 0 }
  validates :idempotency_key, presence: true, length: { maximum: CoinTransaction::KEY_MAX }, uniqueness: true

  scope :waiting, -> { where(released_at: nil) }
  scope :released, -> { where.not(released_at: nil) }

  def waiting? = released_at.nil?
end
