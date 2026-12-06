# The instant a user's coding on one local date reached the 15-minute streak mark (streaks.quick_minutes) COUNTING ONLY coding after the streak
# cooldown ended (the previous counted day's mark plus streaks.cooldown_hours), for the streak cooldown
# (Game::StreakCalculator, streaks.cooldown_hours). The hours ledger only holds per-day totals, so this is the one place a time of day lives.
# Written once per user and date by Hours::Marks during a Hackatime sync, from the coding itself (`heartbeats`: Hackatime's own spans) or, when
# that is not available, the time of the sync that first credited enough post-cooldown time (`sync`). `reached_at` NULL means the day's total
# is at the mark but the post-cooldown coding is not (yet): the day is blocked, and Hours::Marks fills it in on a later sync. A settled day is
# final either way. No personal data beyond the user reference and an instant.
class DayMark < ApplicationRecord
  SOURCES = %w[heartbeats sync].freeze

  belongs_to :user

  validates :local_date, presence: true
  validates :source, inclusion: { in: SOURCES }

  # { Date => Time or nil } for one user over a date range. A date with no row is absent (nothing known: it never blocks a streak day); a date
  # whose value is nil is blocked (see above).
  def self.reached_by_date(user, range) = where(user_id: user.id, local_date: range).pluck(:local_date, :reached_at).to_h

  # The StreakCalculator::Day for `date`: its raw seconds with what `marks` (reached_by_date) knows about when it counted.
  def self.day(seconds, marks, date)
    Game::StreakCalculator::Day.new(raw_seconds: seconds, mark_at: marks[date], blocked: marks.key?(date) && marks[date].nil?)
  end
end
