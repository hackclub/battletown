# One row per person for the NPS cadence and "on the platform" (feature flag `nps`, see app/services/nps/**): when they last
# answered, last dismissed the in-app prompt, were last sent a Slack DM, and when they last used the site. Counters and instants only,
# no text. Created lazily; a missing row means "never closed, never seen" (Nps::Cadence reads nil the same way). `last_seen_at` is
# never shown per person or exported, and `bin/rails nps:prune` sets it to NULL once it is older than `nps.presence_retention_days`.
# Deleted with the user (ON DELETE CASCADE).
class NpsState < ApplicationRecord
  belongs_to :user

  validates :dismissals_in_a_row, :dms_unanswered_in_a_row, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  # The row for a person, created when there is none. Safe under a race (the unique index decides; the loser reads the winner's row).
  def self.for_user(user) = create_or_find_by!(user_id: user.id)

  # When the prompt was last closed by the person themselves: the later of an answer and a dismissal.
  def closed_at = [ last_answered_at, last_dismissed_at ].compact.max
end
