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

  scope :without_content, -> { select(column_names - [ "content" ]) }
  scope :in_order, -> { order(:position) }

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
