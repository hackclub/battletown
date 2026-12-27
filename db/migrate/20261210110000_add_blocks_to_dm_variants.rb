# A wording of an engine DM may be Block Kit pasted from Slack's Block Kit Builder (Dms::BlockKit): when `blocks` is set it is the message, and `body` stays
# the notification text Slack shows in the push and the sidebar. NULL is the plain way: the text and the buttons.
class AddBlocksToDmVariants < ActiveRecord::Migration[8.1]
  def change
    add_column :dm_variants, :blocks, :jsonb
  end
end
