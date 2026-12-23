# A person's claim on one week's merch-track item (see MerchTrack, behind the Flipper flag `merch_track`): one per person per event week (a
# unique index on the week's Friday, `week_starts_on`), no coins, no address (the team arranges delivery with the person on Slack). Created
# only through MerchTrack::Claim and changed only through MerchTrack::Fulfill / MerchTrack::Cancel, which hold the user lock. `item_name` is the
# name as it was when claimed, so a later change to the config reads properly. Deleted with the person by the database (ON DELETE CASCADE).
#
# Claims used to belong to a boss; the `boss_id` column stays until the contract release (old pods still write it) and is ignored here.
class MerchClaim < ApplicationRecord
  STATUSES = %w[requested fulfilled cancelled].freeze

  self.ignored_columns = %w[boss_id]

  belongs_to :user

  validates :item_key, presence: true, length: { maximum: 60 }
  validates :item_name, presence: true, length: { maximum: 100 }
  validates :status, inclusion: { in: STATUSES }
  validates :claimed_at, presence: true
  validates :week_starts_on, presence: true
  validates :week_starts_on, uniqueness: { scope: :user_id }
  validate :a_week_of_the_event

  scope :newest_first, -> { order(claimed_at: :desc, id: :desc) }
  # Requested first (the staff queue), then the rest, newest first inside each group.
  scope :queue_order, -> { order(Arel.sql("CASE status WHEN 'requested' THEN 0 ELSE 1 END"), claimed_at: :desc, id: :desc) }

  STATUSES.each do |name|
    define_method(:"#{name}?") { status == name }
  end

  # The week the claim is for (nil on a bad date).
  def week = Game::Weeks.starting(week_starts_on)

  private

  # Only a Friday on or after the event's first day is a week of the event.
  def a_week_of_the_event
    errors.add(:week_starts_on, "must be the first day (a Friday) of a week of the event") if week_starts_on && week.nil?
  end
end
