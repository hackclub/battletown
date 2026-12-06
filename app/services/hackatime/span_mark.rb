module Hackatime
  # Pure maths over Hackatime heartbeat spans (GET /api/v1/users/my/heartbeats/spans: `{ spans: [{ start_time, end_time, duration }] }`, times as
  # epoch seconds): the instant the running total of coded time reaches `needed` seconds. Used for the streak cooldown's mark time.
  module SpanMark
    module_function

    # `spans` are hashes (string or symbol keys) with start_time and end_time. Returns a Time, or nil when the spans never add up to `needed`.
    # With `not_before` (a Time) only the part of each span at or after it counts: the streak cooldown's "coding after the cooldown ended".
    def instant(spans, needed:, not_before: nil)
      floor = not_before&.to_f
      total = 0.0
      sorted = Array(spans).filter_map do |span|
        next unless span.is_a?(Hash)

        starts = Float(span["start_time"] || span[:start_time], exception: false)
        ends = Float(span["end_time"] || span[:end_time], exception: false)
        starts = [ starts, floor ].max if starts && floor
        [ starts, ends ] if starts && ends && ends > starts
      end.sort
      sorted.each do |starts, ends|
        length = ends - starts
        return Time.at(starts + (needed - total)).utc if total + length >= needed

        total += length
      end
      nil
    end
  end
end
