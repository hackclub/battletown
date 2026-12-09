require "test_helper"

# The cap on what all bonuses together can add to one ship (coins.max_total_bonus_percent), checked at boot.
class Game::BonusCapTest < ActiveSupport::TestCase
  def game_hash = Rails.application.config_for(:game)

  test "the shipped config adds up to exactly +50%: 15 streak + 5 team + 5, 10 and 15 for one quest of each tier" do
    assert_equal 5000, Game::BonusCap.max_bps
    assert_equal 5000, Game::BonusCap.check!
  end

  test "a bigger streak, team or quest percent stops the app from starting" do
    streak = Game::Config.from_hash(game_hash.deep_merge(streaks: { ramp_percent: [ 4.0, 16.0 ] }))
    assert_raises(ArgumentError) { Game::BonusCap.check!(game: streak) }

    team = Teams::Config.from_hash(game_hash.fetch(:team).merge(bonus_percent: 6.0))
    assert_raises(ArgumentError) { Game::BonusCap.check!(team: team) }

    quests = Quests::Config.from_hash(game_hash.fetch(:quests).merge(difficulties: { easy: 5, medium: 10, hard: 20 }))
    error = assert_raises(ArgumentError) { Game::BonusCap.check!(quests: quests) }
    assert_match "55%", error.message
  end

  test "a welcome-back floor above the ramp's top counts as the streak" do
    returning = Game::ReturningBoost::Config.from_hash(game_hash.deep_merge(returning: { floor_bps: 1600 }))
    assert_raises(ArgumentError) { Game::BonusCap.check!(returning: returning) }
  end

  test "raising the cap lets the same bonuses through" do
    roomy = Game::Config.from_hash(game_hash.deep_merge(coins: { max_total_bonus_percent: 60 }))
    quests = Quests::Config.from_hash(game_hash.fetch(:quests).merge(difficulties: { easy: 5, medium: 10, hard: 20 }))
    assert_equal 5500, Game::BonusCap.check!(game: roomy, quests: quests)
  end
end
