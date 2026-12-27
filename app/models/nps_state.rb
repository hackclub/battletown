# One row per person for the NPS cadence (feature flag `nps`, see app/services/nps/**): when they last answered and when they last sent
# the in-app prompt (Orpheus) away, and how many times in a row they have. Counters and instants only, no text. Created lazily (first
# answer or dismissal); a missing row means "never closed" (Nps::Cadence reads nil the same way). The survey is in-app only, so nothing
# here says when someone was last on the site. Deleted with the user (ON DELETE CASCADE).
class NpsState < ApplicationRecord
  belongs_to :user

  validates :dismissals_in_a_row, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  # The row for a person, created when there is none. Safe under a race (the unique index decides; the loser reads the winner's row).
  def self.for_user(user) = create_or_find_by!(user_id: user.id)

  # When the prompt was last closed by the person themselves: the later of an answer and a dismissal.
  def closed_at = [ last_answered_at, last_dismissed_at ].compact.max
end
