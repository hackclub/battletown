# The reviewer's split of one Lapse recording of a ship into art, coding and not working (the rest). Lapse is art unless the reviewer says otherwise, so a
# recording without a row is all art. The ship's totals (`Ship#reviewer_lapse_hours`, `reviewer_lapse_coding_hours`) are written from these rows by `.save_split`
# and are what Ships::Limits reads, so the ship-level bar and the per-recording bars never disagree.
class ShipLapseSplit < ApplicationRecord
  belongs_to :ship, inverse_of: :lapse_splits

  validates :timelapse_id, presence: true, format: { with: /\A[\w-]{1,64}\z/ }
  validates :duration_seconds, :art_seconds, :coding_seconds, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :parts_fit

  def not_working_seconds = duration_seconds - art_seconds - coding_seconds

  # Saves one recording's split and rewrites the ship's totals. Seconds are clamped (art first, then coding) so they always fit the duration; a split that is
  # all art (the default) removes the row. Returns the ship's { cut:, coding: } in seconds, or nil when the ship can no longer be changed.
  def self.save_split(ship, timelapse_id:, duration:, art:, coding:)
    return nil unless ship.status_submitted?

    recorded = ship.lapse_seconds.to_i
    duration = duration.to_i.clamp(0, [ recorded, 1 ].max)
    art = art.to_i.clamp(0, duration)
    coding = coding.to_i.clamp(0, duration - art)
    # The ship row is locked, so two saves at once (the two handles let go together, or two recordings) happen one after the other and the totals are never worked out from half.
    ship.with_lock do
      row = ship.lapse_splits.find_or_initialize_by(timelapse_id: timelapse_id.to_s)
      if art == duration && coding.zero?
        row.destroy! if row.persisted?
      else
        row.update!(duration_seconds: duration, art_seconds: art, coding_seconds: coding)
      end
      totals = totals(ship.lapse_splits.reload, recorded)
      counted_hours = ((recorded - totals[:cut]) / 3600.0).round(2)
      ship.update!(reviewer_lapse_hours: (counted_hours if totals[:cut] >= 36),
                   reviewer_lapse_coding_hours: (([ totals[:coding], recorded - totals[:cut] ].min / 3600.0).round(2) if totals[:coding] >= 36))
      totals
    end
  end

  # What the rows add up to, in seconds, never more than the recorded Lapse time: the part that does not count and the part that was coding.
  def self.totals(rows, recorded)
    cut = [ rows.sum(&:not_working_seconds), recorded ].min
    { cut: cut, coding: [ rows.sum(&:coding_seconds), recorded - cut ].min }
  end

  private

  def parts_fit
    errors.add(:base, "Art and coding cannot be longer than the recording") if art_seconds.to_i + coding_seconds.to_i > duration_seconds.to_i
  end
end
