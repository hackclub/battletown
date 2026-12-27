# When the sign-in lookup of someone's ships in another YSWS last succeeded, for a player who had already finished onboarding (YswsImport::Matcher): so
# Airtable is asked once for them, not at every sign-in. A plain nullable column, so it is safe on a live table.
class AddYswsImportCheckedAtToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :ysws_import_checked_at, :datetime
  end
end
