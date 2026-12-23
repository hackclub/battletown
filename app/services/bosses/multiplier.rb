module Bosses
  # The damage multiplier of a ship: the one place the formula lives, in integers only (thousandths), so swapping it means editing this file
  # and its test table.
  #
  #   steps            = last week's shipped seconds / (step_hours * 3600), whole steps
  #   bonus_milli      = min(max_bonus_milli, steps * bonus_per_step_milli)     (100% is 1000)
  #   multiplier_milli = base_milli * (1000 + bonus_milli) / 1000, rounded down (10 HP an hour is 10_000)
  #
  # The BASE is the boss's own rate (staff choose it); the BONUS only ever raises it, grows with what everybody shipped in the previous
  # Friday-to-Thursday week and is capped as a factor over the base, so changing the base keeps the proportions. More hours last week never
  # lowers the multiplier. The tunables are in config/game.yml (Bosses::Config); every function takes the config so tests can inject one.
  module Multiplier
    module_function

    # The bonus in thousandths of the base (0 to the cap). A negative total counts as nothing.
    def bonus_milli(last_week_seconds, config = Config.current)
      tunables = config.multiplier
      steps = [ last_week_seconds, 0 ].max / tunables.step_seconds
      [ tunables.max_bonus_milli, steps * tunables.bonus_per_step_milli ].min
    end

    # The multiplier for a base rate and last week's shipped seconds. Pure.
    def for_base(base_milli:, last_week_seconds:, config: Config.current)
      base_milli * (1000 + bonus_milli(last_week_seconds, config)) / 1000
    end

    # What a ship submitted at `at` gets on this boss: the boss's own base (not the current setting) and the previous week's figure, which is
    # frozen the first time anything asks for it (Bosses::WeekActivity), so every ship of a week gets the same bonus.
    def for(boss, at:, config: Config.current)
      for_base(base_milli: boss.hp_per_hour_milli, last_week_seconds: last_week_seconds(at), config: config)
    end

    # The seconds everybody shipped in the week before the one holding `at` (UTC date). 0 for the event's first week.
    def last_week_seconds(at) = WeekActivity.seconds_for(Game::Weeks.for(at.utc.to_date).previous)
  end
end
