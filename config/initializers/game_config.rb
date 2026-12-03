# Reads config/game.yml's coin and streak numbers once at boot, so a value Game::Config refuses (a float where a whole number is
# needed, or a deflation multiplier that would make a fraction of a coin an hour) stops the app from starting instead of failing
# at the first ship approval. Coins are always whole: see Coins::Conversion.
Rails.application.config.after_initialize do
  Game::Config.current
end
