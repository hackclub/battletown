# One kind of engine DM (a cheer, a project-link question ...): when it may go out, to whom, how often, and the copy variants it picks from
# (DmVariant). It is created switched off. Nothing here sends: Dms::Engine.offer is the one way a DM is offered, and it reads this row.
#
# - `trigger`: what offers it ("after_sync", "scheduled", "event:ship_approved"). A label for the admin pages; the code that offers it names it.
# - `audience`: a name from Dms::Audiences (a scope defined in code), checked again by the engine.
# - `preference_kind`: an existing notification kind (ship_reminder ...) whose switch in Settings also turns this message off.
# - `lane`: how much the pacing (Dms::Pacing) may hold it back: "critical" (costs coins or a streak: no daily budget), "comfort" (helpful: shares about 2 a day) or
#   "delight" (a cheer or milestone: never alone when anything else is due). Editable in admin.
# - `counts_toward_caps`: no longer read (the global caps were replaced by the lanes); the column is dropped in a later migration.
# - `holdout_percent` and `test_started_at`: the no-DM comparison group of the running test. Changing `test_started_at` reshuffles who is in it.
# - `winner_variant_id`: set once a winner is picked: everyone gets that variant and nobody is held out.
class DmMessage < ApplicationRecord
  KEY_FORMAT = /\A[a-z][a-z0-9_]{1,59}\z/
  LANES = %w[critical comfort delight].freeze
  TRIGGER_FORMAT = /\A[a-z][a-z_]*(:[a-z0-9_]+)?\z/

  has_many :variants, -> { order(:id) }, class_name: "DmVariant", dependent: :destroy, inverse_of: :dm_message
  has_many :sends, class_name: "DmSend", dependent: nil # the database refuses to delete a message that has been offered
  belongs_to :winner_variant, class_name: "DmVariant", optional: true

  validates :key, format: { with: KEY_FORMAT }, uniqueness: true
  validates :name, presence: true, length: { maximum: 120 }
  validates :trigger, format: { with: TRIGGER_FORMAT }
  validates :audience, inclusion: { in: ->(_) { Dms::Audiences.names } }
  validates :enabled, :counts_toward_caps, inclusion: { in: [ true, false ] }
  validates :lane, inclusion: { in: LANES }
  validates :cooldown_hours, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :max_sends_per_user, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :holdout_percent, numericality: { only_integer: true, in: 0..100 }
  validates :preference_kind, inclusion: { in: ->(_) { Notification::ACTIVE_KINDS - Notification::ENGINE_KINDS } }, allow_nil: true
  validate :winner_is_ours

  def active_variants = variants.where(active: true).order(:id)

  private

  def winner_is_ours
    errors.add(:winner_variant_id, "must be one of this message's variants") if winner_variant && winner_variant.dm_message_id != id
  end
end
