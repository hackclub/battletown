# The reviewer's verdict on one Lapse recording of a ship, made by watching it. Times are real tracked seconds from the start of the recording (the video is
# a sped-up timelapse; the page maps video time to these). `segments` is [[start, end, kind]] with kind "art", "code" or "off" (ineligible), painted as
# the video plays; `seen` is [[start, end]], the stretches actually played; `afk` is [[start, end]] found idle by Lapse::Afk (nil: not run yet), which
# counts as ineligible until the reviewer paints over it. Lapse is art unless said otherwise, so a stretch nobody painted counts as art until the review
# is complete, but a recording is only `complete?` when every stretch is painted (or AFK) and watched.
#
# The ship's totals (`Ship#reviewer_lapse_hours`, `reviewer_lapse_coding_hours`) are written from these rows by `.save_review` and read by Ships::Limits.
class ShipLapseSplit < ApplicationRecord
  KINDS = %w[art code off].freeze
  # A stretch this short or shorter left unpainted or unwatched (rounding, the edge of a frame) does not stop a recording being complete.
  GAP = 2
  # Marks in the per-second grid.
  ART, CODE, OFF, AFK = 1, 2, 3, 4

  belongs_to :ship, inverse_of: :lapse_splits

  validates :timelapse_id, presence: true, format: { with: /\A[\w-]{1,64}\z/ }
  validates :length_seconds, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  # [[start, end, kind]] clamped to 0..length, whole seconds, in order, a later one painting over an earlier; adjacent ones of the same kind joined.
  def self.normalize_segments(raw, length)
    marks = Array.new(length, 0)
    Array(raw).first(2000).each do |segment|
      start, finish, kind = segment_parts(segment, length)
      next unless start && KINDS.include?(kind)

      (start...finish).each { |second| marks[second] = KINDS.index(kind) + 1 }
    end
    runs(marks).filter_map { |start, finish, mark| [ start, finish, KINDS[mark - 1] ] if mark.positive? }
  end

  # [[start, end]] watched, clamped, whole seconds, overlaps joined.
  def self.normalize_ranges(raw, length)
    marks = Array.new(length, 0)
    Array(raw).first(4000).each do |range|
      start, finish = segment_parts(range, length)
      (start...finish).each { |second| marks[second] = 1 } if start
    end
    runs(marks).filter_map { |start, finish, mark| [ start, finish ] if mark.positive? }
  end

  def self.segment_parts(segment, length)
    return nil unless segment.is_a?(Array) && segment.size >= 2

    start = Float(segment[0], exception: false)
    finish = Float(segment[1], exception: false)
    return nil unless start&.finite? && finish&.finite?

    start = start.round.clamp(0, length)
    finish = finish.round.clamp(0, length)
    [ start, finish, segment[2].to_s ] if finish > start
  end

  # Consecutive equal marks as [start, end, mark].
  def self.runs(marks)
    out = []
    marks.each_with_index do |mark, second|
      if out.last && out.last[2] == mark && out.last[1] == second then out.last[1] = second + 1
      else out << [ second, second + 1, mark ]
      end
    end
    out
  end

  # One mark per second: AFK underneath, the reviewer's paint on top.
  def grid
    marks = Array.new(length_seconds, 0)
    Array(afk).each { |start, finish| (start.to_i...[ finish.to_i, length_seconds ].min).each { |second| marks[second] = AFK } }
    Array(segments).each { |start, finish, kind| (start.to_i...[ finish.to_i, length_seconds ].min).each { |second| marks[second] = KINDS.index(kind) + 1 if KINDS.include?(kind) } }
    marks
  end

  # Seconds by what they count as. Unpainted counts as art (the Lapse default) until the review is complete.
  def parts
    counts = grid.tally
    { art: counts.fetch(ART, 0) + counts.fetch(0, 0), code: counts.fetch(CODE, 0), off: counts.fetch(OFF, 0) + counts.fetch(AFK, 0), unpainted: counts.fetch(0, 0), afk: counts.fetch(AFK, 0) }
  end

  def painted? = !long_run?(grid.map { |mark| mark.zero? ? 0 : 1 })

  def watched?
    marks = Array.new(length_seconds, 0)
    Array(seen).each { |start, finish| (start.to_i...[ finish.to_i, length_seconds ].min).each { |second| marks[second] = 1 } }
    !long_run?(marks)
  end

  # Every stretch watched and painted (AFK counts as painted): the recording's required check is done.
  def complete? = length_seconds.positive? && painted? && watched?

  # Saves one recording's paint and watched stretches and rewrites the ship's totals. Returns { cut:, coding: } in seconds, or nil when the ship can no
  # longer be changed.
  def self.save_review(ship, timelapse_id:, length:, segments:, seen:)
    return nil unless ship.status_submitted?

    # The ship row is locked, so two saves at once happen one after the other and the totals are never worked out from half.
    ship.with_lock do
      row = ship.lapse_splits.find_or_initialize_by(timelapse_id: timelapse_id.to_s)
      length = length.to_i.clamp(1, 24 * 3600)
      row.length_seconds = length
      row.segments = normalize_segments(segments, length)
      row.seen = normalize_ranges(seen, length)
      row.save!
      write_totals(ship)
    end
  end

  # Stores what automatic AFK detection found for a recording (a row is made for it if the reviewer has not touched it yet) and rewrites the totals.
  def self.save_afk(ship, timelapse_id:, length:, intervals:)
    return nil unless ship.status_submitted?

    ship.with_lock do
      row = ship.lapse_splits.find_or_initialize_by(timelapse_id: timelapse_id.to_s)
      row.length_seconds = length.to_i.clamp(1, 24 * 3600) if row.new_record?
      row.afk = normalize_ranges(intervals, row.length_seconds)
      row.save!
      write_totals(ship)
    end
  end

  # What the rows add up to, in seconds, never more than the recorded Lapse time: what does not count, and what was coding.
  def self.totals(rows, recorded)
    parts = rows.map(&:parts)
    cut = [ parts.sum { |part| part[:off] }, recorded ].min
    { cut: cut, coding: [ parts.sum { |part| part[:code] }, recorded - cut ].min }
  end

  def self.write_totals(ship)
    recorded = ship.lapse_seconds.to_i
    totals = totals(ship.lapse_splits.reload, recorded)
    ship.update!(reviewer_lapse_hours: (((recorded - totals[:cut]) / 3600.0).round(2) if totals[:cut] >= 36),
                 reviewer_lapse_coding_hours: (([ totals[:coding], recorded - totals[:cut] ].min / 3600.0).round(2) if totals[:coding] >= 36))
    totals
  end

  private

  # A run of more than GAP seconds with mark 0.
  def long_run?(marks)
    run = 0
    marks.each do |mark|
      run = mark.zero? ? run + 1 : 0
      return true if run > GAP
    end
    false
  end
end
