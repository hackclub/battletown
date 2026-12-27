# One run of the DM decider (Dms::Pacing::Decider) for one player that had something to consider: the candidates, the winner, each message that was suppressed with
# the reason, and the numbers the rules used. It holds no wording and no Slack id. `swallowed_critical` marks a critical need left unsent for a reason that is not a
# deliberate deferral: that count should always be zero (the admin messages page shows it). Deleted with the player; old rows are pruned by `dms:decide`.
class DmDecision < ApplicationRecord
  belongs_to :user

  scope :recent, -> { order(ran_at: :desc, id: :desc) }
  scope :swallowed, -> { where(swallowed_critical: true) }
end
