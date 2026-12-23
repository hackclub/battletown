# One approved ship of a YSWS program as last synced from Airtable (YswsImport::Sync). Read at sign-in by email through YswsImport::Source::Local;
# no person data beyond the email the program already holds. Rows are never deleted by a sync, so a failed or partial sync keeps what was there.
class YswsShip < ApplicationRecord
  validates :ysws, inclusion: { in: YswsImport::PROGRAMS }
  validates :record_id, :email, :title, :synced_at, presence: true

  # Without the picture's bytes, but knowing whether there is one.
  scope :listed, -> { select(column_names - [ "screenshot" ]).select("(screenshot IS NOT NULL) AS has_screenshot") }

  def self.normalize(email) = email.to_s.strip.downcase
end
