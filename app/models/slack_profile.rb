# What Battletown keeps from one player's Slack profile (see the migration for the why): a sanitised display name and a
# small re-encoded WebP picture (never the Slack real name), plus the state of the daily refresh (SlackProfiles::Refresh). Reading the list of profiles or a
# status never loads the picture bytes: `without_picture` is the default way to read a row, and only the avatar route loads them (through
# `image_bytes`, which reads R2 when the row has a `picture_storage_key`, else the bytea; the `r2_storage` flag only decides where a NEW picture goes).
class SlackProfile < ApplicationRecord
  include ImageStore::Backed
  stores_image_in ImageStore::Slots::AVATAR

  # What the last attempt came to (the admin page and `rake slack:profile_status` print it). `ok` means a name and picture were read;
  # `no_picture` that Slack has only its default picture for the person (nothing is stored, the generated avatar stays).
  STATUSES = %w[pending ok no_picture missing_scope invalid_auth not_found no_token ratelimited error].freeze
  # The most a stored picture may weigh (the database check is the same number). A 128 px WebP is about 5 KB.
  MAX_PICTURE_BYTES = 100_000
  NAME_MAX = 30
  CONTENT_TYPE = "image/webp".freeze

  belongs_to :user

  validates :status, inclusion: { in: STATUSES }
  validates :display_name, length: { maximum: NAME_MAX }
  validates :picture_bytes, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: MAX_PICTURE_BYTES }, allow_nil: true
  validates :picture_sha256, format: { with: /\A\h{64}\z/ }, allow_nil: true

  scope :without_picture, -> { select(column_names - [ "picture" ]) }
  scope :with_picture, -> { where.not(picture_sha256: nil) }

  class << self
    # The row for `user` without its picture bytes, or nil.
    def for(user) = without_picture.find_by(user_id: user.id)

    # The same for several people in one query: { user id => row }, nothing for a person with no row.
    def for_all(user_ids) = without_picture.where(user_id: user_ids).index_by(&:user_id)

    # The short version tag of the picture to show for this person (the avatar address carries it, so a changed picture is a new
    # address), or nil: no row, the picture switched off, or no picture stored. One small query, never the bytes.
    def picture_version(user_id)
      where(user_id: user_id, use_picture: true).where.not(picture_sha256: nil).pick(:picture_sha256)&.first(10)
    end
  end

  def picture? = picture_sha256.present?

  # Stores a re-encoded picture (SlackProfiles::Avatar's result). With the flag on this PUTS it to R2 first (the one network call: call it outside a
  # transaction, as SlackProfiles::Refresh does), so `save` is the commit. Raises ImageStore::Error when it cannot be stored. The row must have been
  # loaded with its picture (not `without_picture`): every storage column is written, so a replace never leaves a stale key.
  def attach_picture(processed, actor: nil)
    image_slot.attach(self, processed, actor: actor)
  end

  # Clears the picture (the old object, if any, is enqueued for deletion when the row is saved).
  def remove_picture
    image_slot.detach(self)
  end

  # The version tag of the picture to show for this person, from a row already in hand (the same rule as `.picture_version`, which
  # reads it by id): nil when the picture is switched off or none is stored.
  def picture_version = (picture_sha256.first(10) if use_picture && picture?)

  # Whether the next refresh may run now (the daily gate and the back-off after a failure; SlackProfiles::Refresh).
  def due?(now = Time.current)
    return false if next_attempt_at && next_attempt_at > now

    fetched_at.nil? || fetched_at <= now - SlackProfiles::REFRESH_EVERY
  end
end
