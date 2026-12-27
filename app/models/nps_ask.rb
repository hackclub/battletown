# One survey ask for one person (staged timing, flag `nps_stages`, see app/services/nps/asks.rb): a stage the person reached, when it opened and
# how it ended. At most one row per person and stage, so each stage is asked once. `closed_at` and `outcome` are both nil while the ask is
# open (waiting for the gap to end, or due and not yet answered), and both set when it ends:
#
#   answered   a score was given while it was open (Orpheus or the /feedback page)
#   dismissed  the person pressed "Not now" or shooed Orpheus away (one is enough)
#   moot       a "stuck" ask whose person submitted a ship before it was asked
#   expired    a "closing" ask the program outlived
#
# No text, nothing about what the person said. Deleted with the user (ON DELETE CASCADE).
class NpsAsk < ApplicationRecord
  STAGES = %w[played stuck closing].freeze
  OUTCOMES = %w[answered dismissed moot expired].freeze

  belongs_to :user

  validates :stage, inclusion: { in: STAGES }
  validates :outcome, inclusion: { in: OUTCOMES }, allow_nil: true
  validates :opened_at, presence: true

  scope :open_now, -> { where(closed_at: nil) }
  scope :oldest_first, -> { order(:opened_at, :id) }

  def open? = closed_at.nil?
end
