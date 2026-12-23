# One picture in the boss library, managed by staff at /admin/bosses/images. Each new boss gets a random ENABLED one (Bosses::Pool); the boss
# keeps pointing at it, so a picture a boss used can be disabled but never deleted (the database refuses, ON DELETE RESTRICT).
#
# The picture is the re-encoded WebP that ShipImages::Processor produced (the original upload is never kept, so no EXIF, GPS or file name
# survives). It lives in the row's `content` column or, when the `r2_storage` flag was on at upload (or a backfill moved it), in the private R2
# bucket under `storage_key` with `content` NULL: the row's own key decides, and `image_bytes` reads whichever it is. List queries leave the bytes
# out (`without_content`); reading `content` on such a row raises MissingAttributeError, and `content_for` / `image_bytes` are the ways to get
# them, to serve a picture. The same bytes can only be in the library once (`sha256` is unique). Nothing here is about a person.
#
# The description (`alt`) is optional when a picture is added: an empty one becomes DEFAULT_ALT, so a bulk upload is one step and every
# picture in the pool always has some alt text for screen readers; staff can write a better one afterwards. `lock_version` makes two admins
# saving the same picture at once a friendly "someone else changed it" instead of a silent overwrite.
class BossImage < ApplicationRecord
  include ImageStore::Backed
  stores_image_in ImageStore::Slots::BOSS

  ALT_MAX = 200
  DEFAULT_ALT = "A boss".freeze
  CONTENT_TYPE = "image/webp".freeze
  # NUL and the other control characters (a NUL byte makes the database driver raise), and the text-direction overrides and isolates that
  # could make a description read backwards. Tabs and line breaks never get this far: the description is squished first.
  UNSAFE_ALT = /[\p{Cc}\u200E\u200F\u202A-\u202E\u2066-\u2069]/
  UNSAFE_ALT_MESSAGE = "can't contain control characters or text-direction overrides".freeze
  LIBRARY_LOCK = "boss_images:library".freeze

  has_many :bosses, inverse_of: :boss_image, dependent: nil

  normalizes :alt, with: ->(alt) { alt.to_s.squish.presence }

  before_validation :default_alt

  validates :alt, length: { maximum: ALT_MAX }
  validate :alt_is_safe
  validates :width, :height, numericality: { only_integer: true, greater_than: 0 }
  validates :byte_size, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: ShipImage::MAX_BYTES_CEILING }
  validates :sha256, format: { with: /\A\h{64}\z/ }, uniqueness: { message: "is already in the library" }

  scope :without_content, -> { select(column_names - [ "content" ]) }
  # The pictures a new boss may get.
  scope :eligible, -> { where(enabled: true) }
  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

  def self.unsafe_alt?(text) = text.to_s.scrub.match?(UNSAFE_ALT)

  # Runs the block (adding pictures) with the library locked, so the cap holds however many uploads arrive at once: each one checked for room
  # BEFORE the lock, and two of them could both see the last free place. The lock is a transaction-level advisory lock on the library (not a
  # row lock, so nothing else waits for it), released at commit. Yields how many more pictures fit; the block returns what it wants back.
  def self.with_library_lock
    transaction do
      connection.execute("SELECT pg_advisory_xact_lock(hashtext(#{connection.quote(LIBRARY_LOCK)}))")
      connection.clear_query_cache # what this request counted before it waited is out of date now
      yield [ Bosses::ArtConfig.current.max_library_images - count, 0 ].max
    end
  end

  # The bytes of a picture, loaded on their own (from R2 when the row has an object key). Nil when there is no such picture. Raises
  # ImageStore::Unavailable when R2 cannot answer.
  def self.content_for(id) = without_content.find_by(id: id)&.image_bytes

  # Stores a picture made by ShipImages::Processor (a ShipImages::Processed). With the flag `r2_storage` on this PUTS the object to R2 first, so call
  # it outside a database transaction; raises ImageStore::Error when it cannot be stored. The description is set separately (`alt=`).
  def attach(processed, actor: nil)
    staged = image_slot.attach(self, processed, actor: actor)
    assign_attributes(width: processed.width, height: processed.height)
    staged
  end

  # Stores a picture whose object was put before (the upload puts every file first, then adds the rows under the library lock, which must never
  # wait on the network). `staged` is what `ImageStore::Slot#stage` returned for it.
  def attach_staged(processed, staged)
    assign_attributes(image_slot.attributes_for(processed, staged).merge(width: processed.width, height: processed.height))
    r2_staged(staged.stored.key) if staged.stored
  end

  # The version in the thumbnail's URL: it changes with the picture, so the day-long cache can never show an old one.
  def version = sha256.to_s.first(12)

  # Whether any boss ever used it (then it can only be disabled).
  def in_use? = bosses.exists?

  def alt_text = alt.presence || DEFAULT_ALT

  def self.human_attribute_name(attribute, options = {})
    attribute.to_s == "alt" ? "Description" : super
  end

  private

  def alt_is_safe
    errors.add(:alt, UNSAFE_ALT_MESSAGE) if self.class.unsafe_alt?(alt)
  end

  def default_alt
    self.alt = DEFAULT_ALT if alt.blank?
  end
end
