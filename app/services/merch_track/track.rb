module MerchTrack
  # Which item an event week earns: week N (Game::Weeks, week 1 starts on weeks.starts_on) earns the Nth item of `week_items`. Past the end of
  # the list it depends on `after_last_week` (nothing, or the last item again). The weeks come from the calendar, not from bosses, so the track
  # never stops, never skips and never shifts because of what staff did with the boss chain.
  module Track
    # One row of the track page: an event week (a Game::Weeks::Week, with its dates) and the item it earns.
    Entry = Data.define(:week, :item) do
      def number = week.number
    end

    module_function

    # 0 for week 1, 1 for week 2, and so on. A week before the event has no place on the track (negative, so no item).
    def index_for(week) = week.number - 1

    def item_for(week, config: Config.current) = config.item_for(index_for(week))

    # Everything the track page lists: one row per week with an item, from week 1 on. The first `week_items` weeks are listed from the start
    # so the whole track is visible in advance; with `after_last_week: repeat_last` the weeks after them are listed as they begin.
    def weeks(config: Config.current, today: Time.current.utc.to_date)
      last = config.items.size
      last = [ last, Game::Weeks.current(today).number ].max if config.after_last_week == "repeat_last"
      (1..last).filter_map do |number|
        week = Game::Weeks.week_starting(Game::Weeks.event_start + (7 * (number - 1)))
        item = config.item_for(index_for(week))
        Entry.new(week: week, item: item) if item
      end
    end
  end
end
