module Game
  # The guard on what ALL bonuses together can add to one ship (config/game.yml coins.max_total_bonus_percent). The bonuses add
  # (coins = base x (1 + streak + crew + quests)), each a percent of the ship's base coins, so the most a ship can gain is the best
  # streak day (the ramp's top, or the welcome-back floor if that is higher) plus the team bonus plus the quests it can carry (one of
  # each tier, the `max_per_ship` biggest: Quests::Config#max_percent). Checked once at boot (config/initializers/game_config.rb):
  # a game.yml edit that would let a ship pass the cap stops the app from starting instead of paying more than the shop is priced for.
  #
  # The payouts round every bonus row DOWN (Coins::Conversion), so the coins paid stay within the exact bonus and so within the cap.
  module BonusCap
    module_function

    # The most one ship can gain, in basis points of its exact base coins.
    def max_bps(game: Game::Config.current, quests: Quests::Config.current, team: Teams::Config.current, returning: ReturningBoost::Config.current)
      streak = [ game.ramp_bps.max, returning.floor_bps ].max
      streak + team.bonus_bps + quests.max_percent * 100
    end

    # Raises ArgumentError when the configured bonuses can pass coins.max_total_bonus_percent.
    def check!(game: Game::Config.current, quests: Quests::Config.current, team: Teams::Config.current, returning: ReturningBoost::Config.current)
      most = max_bps(game: game, quests: quests, team: team, returning: returning)
      return most if most <= game.max_total_bonus_bps

      raise ArgumentError, "game.yml: the bonuses can add #{format('%g', most / 100.0)}% to a ship (streak + team + one quest per tier), " \
                           "more than coins.max_total_bonus_percent (#{format('%g', game.max_total_bonus_bps / 100.0)}%)"
    end
  end
end
