# Staff gave one person the event's sticker by hand (for a case the rules miss, such as a ship sent back for changes and shipped again after the event
# ended). A granted person counts as having earned it (ShipEvents::Progress) and claims it the usual way. One per person per event; the staff member and
# the time are kept, and an audit row is written with it (ShipEvents::Grant). Deleted with the event or the person by the database; `granted_by_id` is
# nulled when that staff member is deleted.
class ShipEventGrant < ApplicationRecord
  NOTE_MAX = 200

  belongs_to :ship_event
  belongs_to :user
  belongs_to :granted_by, class_name: "User", optional: true

  before_validation { self.note = note.to_s.squish.presence }

  validates :note, length: { maximum: NOTE_MAX }
  validates :user_id, uniqueness: { scope: :ship_event_id, message: "already has the sticker granted for this event" }
end
