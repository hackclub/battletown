# Two times about the text of an entry, never the text itself:
# - `text_added_at`: when a later answer the same day added text to an entry that was already there (Nps::DayEntry), so /admin/nps can say
#   that the text in a box was written at more than one time. NULL for an entry written once, or only given a new score since.
# - `text_written_at`: when text was last written into the entry (by its first answer or a later one), so Orpheus can tell who wrote
#   feedback in the last few days (Nps::Feedback.wrote_recently?) even when a score came later. NULL while the entry has no text. Existing
#   entries with text were written in one go, at `answered_at`.
class AddTextTimesToNpsResponses < ActiveRecord::Migration[8.1]
  def change
    add_column :nps_responses, :text_added_at, :datetime
    add_column :nps_responses, :text_written_at, :datetime

    up_only do
      execute "UPDATE nps_responses SET text_written_at = answered_at WHERE doing_well IS NOT NULL OR improve IS NOT NULL"
    end
  end
end
