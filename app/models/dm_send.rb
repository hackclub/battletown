# One offer of an engine DM to one person: held out (the comparison group, nothing sent), queued, sent, skipped or failed. The `token` is the
# credential of the tracked links (/m/:token). `vars` is the snapshot of the values the copy was built from, so a message reads the same when it is
# retried or looked at later. Deleted with the person (ON DELETE CASCADE); `notification_id` is not a foreign key because old outbox rows are pruned.
class DmSend < ApplicationRecord
  STATUSES = %w[held_out queued sent skipped failed].freeze
  # The statuses that count as "this person was offered it" for cooldowns and caps (a held-out row counts too, so the comparison group is held to the same
  # rhythm as the people who got the message). Test sends never count.
  COUNTED_STATUSES = %w[held_out queued sent].freeze
  # When the offer happened, for the caps: when it went out, or when it was made while it waits (quiet hours, retries).
  STAMP = "COALESCE(dm_sends.sent_at, dm_sends.created_at)".freeze

  belongs_to :user
  belongs_to :dm_message
  belongs_to :dm_variant, optional: true

  # The delights (a cheer, a milestone) that rode as the first line of this message (Dms::Pacing::Folding): their own sends, pointing at the one that carried them.
  def folded = DmSend.where(host_send_id: id)

  before_validation :set_token, on: :create

  validates :status, inclusion: { in: STATUSES }
  validates :subject_key, presence: true, length: { maximum: 100 }
  validates :token, presence: true, uniqueness: true
  validates :holdout, :test, inclusion: { in: [ true, false ] }

  scope :counted, -> { where(test: false, status: COUNTED_STATUSES) }

  private

  def set_token
    self.token ||= SecureRandom.urlsafe_base64(24)
  end
end
