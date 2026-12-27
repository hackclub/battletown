module Bosses
  # Which boss is live. There is exactly one, the row whose `ended_at` is NULL (nil only on an empty database, before the first boss is seeded).
  # A defeat never rests on the stage: the successor is created in the same transaction, so a card never shows a boss that is down and waiting.
  module Current
    module_function

    # The boss taking hits right now, or nil.
    def live = Boss.live.first

    # The boss that was alive at an instant (spawned at or before it, not yet ended), else `:none`. For history; the live boss is `live`.
    def at(instant = Time.current) = Boss.live_at(instant).first || :none
  end
end
