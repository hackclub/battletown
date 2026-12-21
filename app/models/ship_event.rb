# A ship event: a window in which shipping `goal_seconds` of approved hours earns a limited sticker (a prize of kind `event`, see ShopItem). Staff write it
# at /admin/ship_event, so starting one needs no deploy. One event runs at a time (two windows may not overlap). `starts_at` and `ends_at` are instants
# (stored in UTC); a ship counts when it was SUBMITTED in [starts_at, ends_at) (ShipEvents::Progress has the whole rule).
#
#   ShipEvent.current   # the event to show now: the one that started most recently (nil before the first one starts)
#
# Everything about a person's standing is computed from their ships when it is read (ShipEvents::Progress); nothing here is stored per person except
# a staff grant (ShipEventGrant) and the claim itself, which is an order of kind `event_sticker` (ShipEvents::Claim).
class ShipEvent < ApplicationRecord
  KEY_FORMAT = /\A[a-z0-9_]{1,40}\z/
  NAME_MAX = 80
  DEFAULT_GOAL_SECONDS = 5 * 3600
  GOAL_SECONDS_MAX = 1000 * 3600

  has_many :grants, class_name: "ShipEventGrant", dependent: nil, inverse_of: :ship_event

  attr_readonly :key

  before_validation :normalize_text

  validates :key, format: { with: KEY_FORMAT, message: "can only use lowercase letters, numbers and underscores (up to 40)" },
                  uniqueness: { message: "is already used by another event" }
  validates :name, presence: true, length: { maximum: NAME_MAX }
  validates :starts_at, :ends_at, presence: true
  validates :goal_seconds, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: GOAL_SECONDS_MAX }
  validate :ends_after_start
  validate :no_other_event_at_the_same_time
  validate :prize_is_an_event_prize

  # What staff read in the error box at /admin/ship_event ("The end has to be after the start", not "Ends at has to be ...").
  ERROR_NAMES = { "starts_at" => "The start", "ends_at" => "The end", "goal_seconds" => "The goal", "prize_key" => "The prize", "name" => "The name", "key" => "The key" }.freeze

  def self.human_attribute_name(attribute, options = {}) = ERROR_NAMES.fetch(attribute.to_s) { super }

  scope :newest_first, -> { order(starts_at: :desc, id: :desc) }

  # The event to show now: the latest one that has started. Claiming stays open after it ends, so this does not look at `ends_at`.
  def self.current(now: Time.current) = where(starts_at: ..now).newest_first.first

  def window = starts_at...ends_at

  def running?(now = Time.current) = window.cover?(now)

  def ended?(now = Time.current) = now >= ends_at

  def upcoming?(now = Time.current) = now < starts_at

  def goal_hours = goal_seconds / 3600.0

  def prize = Prize.find(prize_key)

  # The idempotency key of the claim order: one per person per event (the unique index on orders (user_id, idempotency_key)).
  def order_key = "event_sticker:#{key}"

  private

  def normalize_text
    self.key = key.to_s.strip if new_record?
    self.name = name.to_s.squish
    self.prize_key = prize_key.to_s.strip
  end

  def ends_after_start
    errors.add(:ends_at, "has to be after the start") if starts_at && ends_at && ends_at <= starts_at
  end

  def no_other_event_at_the_same_time
    return unless starts_at && ends_at && ends_at > starts_at

    clash = self.class.where.not(id: id).where("starts_at < ? AND ends_at > ?", ends_at, starts_at).first
    errors.add(:base, "Only one event can run at a time: this one overlaps \"#{clash.name}\".") if clash
  end

  # Only a prize kept for events: a paid item must never be given away by an event.
  def prize_is_an_event_prize
    prize = Prize.find(prize_key)
    errors.add(:prize_key, "has to be an event prize from the shop items") unless prize&.event?
  end
end
