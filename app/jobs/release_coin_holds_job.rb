# Releases the coins held for a boss that has ended (Coins::Hold.release_boss), queued after the transaction that ended it commits. Safe to repeat and to
# run twice at once. A failure is retried a few times; whatever is left is picked up by the hourly reconcile (Coins::Hold.reconcile).
class ReleaseCoinHoldsJob < ApplicationJob
  queue_as :default
  retry_on StandardError, wait: :polynomially_longer, attempts: 5

  def perform(boss_id)
    Coins::Hold.release_boss(Boss.find_by(id: boss_id))
  end
end
