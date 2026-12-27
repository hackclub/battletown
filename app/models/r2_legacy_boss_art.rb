# The `bosses` table seen only for its dead art_* picture family (art_content, art_storage_key ...). `Boss` hides those columns (ignored_columns) and
# nothing reads them at runtime; this plain model on the same table is how the backfill, verify, sweep and the admin counts reach them. Never
# used to serve a picture, never written by a request.
class R2LegacyBossArt < ApplicationRecord
  self.table_name = "bosses"
  self.ignored_columns = []
end
