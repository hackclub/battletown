# When a later answer the same day added text to an entry that was already there (Nps::DayEntry), so /admin/nps can say that the text in a box
# was written at more than one time. NULL for an entry written once, or only given a new score since. A time, never the text.
class AddTextAddedAtToNpsResponses < ActiveRecord::Migration[8.1]
  def change
    add_column :nps_responses, :text_added_at, :datetime
  end
end
