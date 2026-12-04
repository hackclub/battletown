# The instant a user's coding on one local date reached the 15-minute streak mark (streaks.quick_minutes), for the streak cooldown
# (Game::StreakCalculator, streaks.cooldown_hours). The hours ledger only holds per-day totals, so this is the one place a time of day lives.
# Written once per user and date by Hours::Marks during a Hackatime sync, from the coding itself (`heartbeats`: Hackatime's own spans) or, when
# that is not available, the time a sync first saw the total at the mark (`sync`). A row can be improved while its day is unsettled (see
# Hours::Marks); a settled day's streak is final either way. No personal data beyond the user reference and an instant.
class DayMark < ApplicationRecord
  SOURCES = %w[heartbeats sync].freeze

  belongs_to :user

  validates :local_date, :reached_at, presence: true
  validates :source, inclusion: { in: SOURCES }

  # { Date => Time } for one user over a date range; dates with no mark are absent.
  def self.reached_by_date(user, range) = where(user_id: user.id, local_date: range).pluck(:local_date, :reached_at).to_h
end
