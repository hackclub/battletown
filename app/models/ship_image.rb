# A screenshot attached to a ship (flag `ship_screenshots`). `content` is always the re-encoded WebP that
# ShipImages::Processor produced: the original upload is never stored, so no EXIF/GPS, no embedded text and no file name
# survive. Up to three per ship (`position` 1..3, unique per ship), deleted with the ship and with the user by the
# database (ON DELETE CASCADE). Only the owner and staff can see one (ShipImagesController).
#
# Listing a ship's images never loads the bytes: `Ship#images` uses `without_content`, and reading `content` on such a
# row raises ActiveModel::MissingAttributeError. The bytes come from `image_bytes` (ImageStore::Backed), which reads the row's own copy: the
# private R2 bucket when the row has an object key (`storage_key`, `content` is then NULL), else the bytea column. Where NEW screenshots go is
# the `r2_storage` flag (ShipImages::Plan#stage!); a row's key decides where ITS bytes are, so the flag never strands a picture.
class ShipImage < ApplicationRecord
  include ImageStore::Backed
  stores_image_in ImageStore::Slots::SHIP

  POSITIONS = (1..5).freeze
  ALT_MAX = 140
  # The schema's hard ceiling (db check ship_images_byte_size_check); config can lower the upload limit, never raise it.
  MAX_BYTES_CEILING = 5_000_000
  CONTENT_TYPE = "image/webp".freeze
  # What an upload may be (the processor reads these four by their bytes, not by the name or type the browser sends); the form's accept list and its client-side check.
  UPLOAD_TYPES = %w[image/png image/jpeg image/webp image/gif].freeze

  belongs_to :ship
  belongs_to :user

  before_validation :normalize_alt

  validates :position, inclusion: { in: POSITIONS }
  validates :width, :height, numericality: { only_integer: true, greater_than: 0 }
  validates :byte_size, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: MAX_BYTES_CEILING }
  validates :sha256, format: { with: /\A\h{64}\z/ }
  validates :alt, length: { maximum: ALT_MAX }
  validate :belongs_to_the_ships_owner

  # `thumb` (the small rendition) is bytes too, so no list ever loads it either; ShipImagesController reads it on its own.
  scope :without_content, -> { select(column_names - %w[content thumb]) }
  scope :in_order, -> { order(:position) }

  # The small rendition's bytes (a few KB, WebP). A row stored before renditions existed has none: it is made from the stored picture the first time it is asked
  # for and saved (a plain UPDATE of this one column, only while it is still empty, so two requests at once write the same thing and neither loses). If the picture
  # will not decode, the full picture is returned, never an error. Raises ImageStore::Unavailable when R2 cannot give the original.
  def thumb_bytes
    existing = self.class.where(id: id).pick(:thumb)
    return existing if existing

    made = ShipImages::Processor.thumbnail(image_bytes || return)
    self.class.where(id: id, thumb: nil).update_all(thumb: made)
    made
  rescue Vips::Error
    Rails.logger.info("ShipImage: could not make a rendition (Vips::Error)")
    image_bytes
  end

  # Gives every picture staff can see its place in the reviewers' order, so staff additions and reordering never touch the player's own `position`.
  def self.fix_staff_order!(ship)
    where(ship_id: ship.id, staff_removed: false).order(Arel.sql("COALESCE(staff_position, position), id")).pluck(:id).each_with_index do |id, index|
      where(id: id).update_all(staff_position: index + 1)
    end
  end

  # What a screenshot says to a screen reader: a description stored before the field was removed, else a plain default that names the project.
  def alt_text(project_name = nil) = alt.presence || (project_name.present? ? "Screenshot #{position} of #{project_name}" : "Screenshot #{position}")

  private

  def normalize_alt
    self.alt = alt.to_s.squish.presence
  end

  def belongs_to_the_ships_owner
    errors.add(:user, "must be the ship's owner") if ship && user_id != ship.user_id
  end
end
