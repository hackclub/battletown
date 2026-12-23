# Reads config/game.yml's coin and streak numbers once at boot, so a value Game::Config refuses (a float where a whole number is
# needed, or a deflation multiplier that would make a fraction of a coin an hour) stops the app from starting instead of failing
# at the first ship approval. Coins are always whole: see Coins::Conversion. Then the bonuses together (streak, team, quests) are
# checked against coins.max_total_bonus_percent (Game::BonusCap), so no config edit can quietly let a ship earn more.
Rails.application.config.after_initialize do
  Game::Config.current
  Game::BonusCap.check!
end
