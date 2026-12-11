module Dashboard
  # About how many coins the time coded since the last ship turns into once the ship is approved, at today's bonus: whole coins, by the same rule and the same sum as
  # Coins::ShipPayout for that time on one day (the exact units of Coins::Conversion.units_between, gradient included, rounded to the nearest coin, a half rounding up,
  # plus the exact bonus rounded down). The prize plan counts it as progress and the ship pop-up shows it, so both say the same number.
  #
  # It is an estimate, always said with "about": it ignores the cutoff before which hours never deflate, uses today's bonus for the whole window, and a reviewer may
  # approve less time than was coded. Nothing here is stored. Zero with no project or no coding.
  module ShipEstimate
    module_function

    def coins(presenter)
      project = presenter.project
      for_seconds(project&.window_seconds.to_i, first_ship: project&.first_ship || false, bonus_bps: presenter.active_bonus_bps)
    end

    # The same sum for any window: `bonus_bps` is the streak bonus in basis points (1 bp = 0.01%).
    def for_seconds(seconds, first_ship:, bonus_bps:, config: Game::Config.current)
      units = Coins::Conversion.units_between(0, seconds, first_ship: first_ship, config: config)
      Coins::Conversion.round_units_to_coins(units) + Coins::Conversion.floor_units_to_coins(units * bonus_bps, scale: 10_000)
    end
  end
end
