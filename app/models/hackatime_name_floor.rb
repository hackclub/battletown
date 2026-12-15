# One record from another program that already counted a person's time on a Hackatime name (Ships::DoubleClaimFloor writes it, from the Unified YSWS DB).
# The name then counts only from the day after `cutoff_date` (DAYS_AFTER_CUTOFF, one place to change). Rows are kept for good: staff lift one with a
# typed reason and it stops counting. Behind the Flipper flag `double_claim_floor`: with it off every reader behaves as if there were no rows.
class HackatimeNameFloor < ApplicationRecord
  # Decision 2: time coded ON the cutoff date is left out too, so the name counts from the day after. Set to 0 to count the cutoff day itself.
  DAYS_AFTER_CUTOFF = 1
  SOURCES = %w[approved_at created_at].freeze

  belongs_to :user
  belongs_to :ship, optional: true
  belongs_to :lifted_by, class_name: "User", optional: true, foreign_key: :lifted_by_id # no database key: see the migration

  validates :hackatime_project, presence: true
  validates :cutoff_source, inclusion: { in: SOURCES }
  validates :source_record_id, presence: true
  validates :lifted_reason, length: { maximum: 200 }

  scope :standing, -> { where(lifted_at: nil) }

  def self.enabled? = Features.enabled?(:double_claim_floor)

  # { name => the first local date that counts }, the latest standing cutoff per name; {} with the flag off.
  def self.counts_from(user_id, names)
    return {} if names.blank? || !enabled?

    standing.where(user_id: user_id, hackatime_project: names).group(:hackatime_project).maximum(:cutoff_date).transform_values { |date| date + DAYS_AFTER_CUTOFF }
  end

  def lifted? = lifted_at.present?
end
