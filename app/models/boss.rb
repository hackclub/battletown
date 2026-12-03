# The community boss. There is exactly ONE live boss at a time: the row whose `ended_at` is NULL (a partial unique index, `bosses_one_live`,
# refuses a second). When it is defeated its successor is created in the same transaction (Bosses::Chain, Bosses::Spawn), so there is no
# queue, no schedule and no waiting state. A boss is not about a person, so there is no user reference.
#
# A boss is a name, a picture, health in HP and a BASE rate (HP one shipped hour deals), all copied when it spawns from the name list, the
# picture library and the next-boss settings that staff manage at /admin/bosses, so editing those later never changes a boss that exists.
# The rate is stored in thousandths (10 HP an hour is 10_000). What a ship actually deals is its own `damage_multiplier_milli` (the base times
# the activity bonus, fixed when it was submitted), so damage is derived from ships and never stored here (Bosses::Damage); coding alone
# never hurts a boss. `defeated_at` is set once and never cleared; a defeat sets `ended_at` to the same instant, and the predecessor's
# `ended_at` equals its successor's `spawned_at`. `number` is the chain position (the first boss is 1) (a boss is called just "Boss" when the name list is empty).
#
# Its picture is a row of the library (BossImage), or none: then the built-in placeholder is used. The association is loaded without the
# picture bytes, so lists never read them.
#
# `lock_version` is kept from when bosses were edited by hand. The columns from the weekly design (starts_on, ends_on, closed_at, hp_seconds,
# art_key and the art_* columns) are still in the table for the pods of the previous release and are ignored here; the next release drops them.
class Boss < ApplicationRecord
  self.ignored_columns = %w[starts_on ends_on closed_at hp_seconds art_key art_content art_width art_height art_byte_size art_sha256 art_alt art_storage_key]

  # The built-in picture (app/assets/images/bosses/<key>.webp), used by a boss with no picture of its own, with its alt text.
  ARTS = {
    "placeholder" => "A tall armoured boss in a white cat-eared helmet, holding a huge spiked blade"
  }.freeze
  PLACEHOLDER_ART = "bosses/placeholder.webp".freeze
  PLACEHOLDER_SIZE = [ 480, 376 ].freeze
  NAME_LENGTH = 1..60
  # The most health a boss can have, in HP; keeps HP-seconds far from the integer limits. The database checks the same range.
  HP_RANGE = 1..100_000
  # The base rate in thousandths of an HP per hour: 0.1 to 1000 HP an hour. The database checks the same range.
  HP_PER_HOUR_MILLI_RANGE = 100..1_000_000

  # The two ends of a boss's life as SQL, for queries that look for the bosses alive at some moment (one definition for every caller).
  WINDOW_START_SQL = "bosses.spawned_at".freeze
  WINDOW_END_SQL = "COALESCE(bosses.ended_at, 'infinity'::timestamp)".freeze

  # Loaded without the picture bytes, so lists and the stage never read them.
  belongs_to :boss_image, -> { without_content }, optional: true

  # The one boss taking hits (nil only on an empty database).
  scope :live, -> { where(ended_at: nil) }
  # The boss alive at an instant: spawned at or before it and not yet ended (half open: the instant a boss ends belongs to its successor).
  scope :live_at, ->(instant) { where("#{WINDOW_START_SQL} <= :at AND #{WINDOW_END_SQL} > :at", at: instant.utc) }
  scope :recent_first, -> { order(number: :desc) }

  normalizes :name, with: ->(name) { name.to_s.squish }

  validates :name, length: { in: NAME_LENGTH }
  validates :hp, numericality: { only_integer: true, in: HP_RANGE }
  validates :hp_per_hour_milli, numericality: { only_integer: true, in: HP_PER_HOUR_MILLI_RANGE }
  validates :number, numericality: { only_integer: true, greater_than: 0 }
  validates :number, uniqueness: true
  validates :spawned_at, presence: true
  validate :ended_not_before_spawned
  validate :defeat_ends_the_boss
  validate :defeat_is_final, on: :update
  validate :end_is_final, on: :update

  # Whether it has a picture of its own from the library. Safe on a row loaded without the picture bytes.
  def art? = boss_image.present?

  # The picture the pages show: the library picture (served by BossArtsController; the version changes with the picture, so the long
  # cache is safe), else the built-in asset path (for image_tag).
  def art_path
    return PLACEHOLDER_ART unless art?

    Rails.application.routes.url_helpers.boss_art_path(id, v: boss_image.sha256.first(12))
  end

  # What a screen reader hears for the picture: the staff-written description of a library picture, else the built-in picture's.
  def art_alt_text = (boss_image.alt.presence if art?) || ARTS.fetch("placeholder")

  # [width, height] of the picture as drawn: the library picture's own size, else the placeholder's.
  def art_dimensions = art? ? [ boss_image.width, boss_image.height ] : PLACEHOLDER_SIZE

  # Health in HP-seconds, the unit damage is added up in (an HP is an hour's worth at 1 HP an hour: 3600 seconds).
  def hp_seconds = hp * 3600

  def defeated? = defeated_at.present?

  def live? = ended_at.nil?

  # :live (taking hits), :defeated, or :ended (a boss from before the chain that ended without being defeated; shown in history only).
  def phase
    if live? then :live
    elsif defeated? then :defeated
    else :ended
    end
  end

  def self.human_attribute_name(attribute, options = {})
    case attribute.to_s
    when "hp" then "Health"
    when "hp_per_hour_milli" then "Damage per hour"
    else super
    end
  end

  private

  def ended_not_before_spawned
    errors.add(:ended_at, "can't be before the boss spawned") if ended_at && spawned_at && ended_at < spawned_at
  end

  # A defeat ends the boss, in the same instant (the database checks it too).
  def defeat_ends_the_boss
    errors.add(:defeated_at, "needs the boss to have ended") if defeated_at && ended_at.nil?
  end

  # A defeat is history: it cannot be cleared or moved, even if a correction later lowers the damage.
  def defeat_is_final
    errors.add(:defeated_at, "can't be changed once set") if defeated_at_changed? && defeated_at_was.present?
  end

  # An ended boss never comes back to life.
  def end_is_final
    errors.add(:ended_at, "can't be changed once set") if ended_at_changed? && ended_at_was.present?
  end
end
