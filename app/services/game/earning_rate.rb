require "bigdecimal"

module Game
  # What a player earns for an approved hour right now, and what would raise it: the one place the dashboard's earning line, the
  # boosts pop-up and their tests read. Never a view's own sum.
  #
  # The base is Game::Config#coins_per_hour. Three boosts sit on top, and they ADD (their percents are summed, never multiplied):
  #   streak  the streak bonus a day coded today earns (Game::BonusRamp through the caller's projected_bps, which carries the
  #           welcome-back floor, so the line agrees with what Game::Settle will store),
  #   crew    Teams::Config#bonus_bps, once a crewmate has also coded today (Teams::Today),
  #   quest   Quests::Bonus.percent_for(user), only while the `quests` flag is on and that class exists (it ships in a separate change).
  # A boost whose flag is off is left out entirely. A boost that exists but has not unlocked today (no coding yet, nobody in the crew
  # has coded) is kept as a part with `active: false`, so the page can say what would raise the rate; it adds nothing to the number.
  #
  # The rate is shown the way coins are: the exact value (base x (100% + boosts)) rounded once to a whole coin, a half rounding
  # up (Coins::Conversion's rule). Percents stay exact, in basis points (1 bp = 0.01%).
  #
  # Merch is not coins and is never part of this.
  class EarningRate
    Part = Data.define(:key, :bps, :active) do
      def percent = BigDecimal(bps) / 100
    end

    attr_reader :base, :parts

    # `streak_bps:` the bonus a qualifying day today earns (0 when there is none to show); `streak_active:` today has reached the
    # 15-minute mark. `crew:` a Teams::Today (or nil with the team flag off).
    def self.for(user, streak_bps:, streak_active:, crew: nil, config: Game::Config.current, team_config: Teams::Config.current)
      parts = [ Part.new(key: :streak, bps: streak_bps.to_i, active: !!streak_active) ]
      parts << Part.new(key: :crew, bps: team_config.bonus_bps, active: crew.unlocked?) if crew&.in_crew? && crew.size >= 2
      quest = quest_bps(user)
      parts << Part.new(key: :quest, bps: quest, active: quest.positive?) if quest
      new(base: config.coins_per_hour, parts: parts)
    end

    # Quests::Bonus is built on its own branch. Nothing here depends on it: no class, no flag, no line.
    def self.quest_bps(user)
      return unless Features.enabled?(:quests, user)
      return unless defined?(Quests::Bonus) && Quests::Bonus.respond_to?(:percent_for)

      (BigDecimal(Quests::Bonus.percent_for(user).to_s) * 100).round.to_i
    end

    def initialize(base:, parts:)
      @base = base
      @parts = parts.freeze
    end

    def part(key) = parts.find { |part| part.key == key }

    def active_parts = parts.select(&:active)

    # Basis points added on top of the base right now (the sum of the active boosts), and what they would add with everything unlocked.
    def active_bps = active_parts.sum(&:bps)

    def potential_bps = parts.sum(&:bps)

    # Whole coins an approved hour earns now / with every boost unlocked.
    def coins_per_hour = coins_at(active_bps)

    def potential_coins_per_hour = coins_at(potential_bps)

    # Whether something is still locked today that would raise the rate.
    def raisable? = parts.any? { |part| !part.active && part.bps.positive? }

    private

    def coins_at(bps) = ((base * (10_000 + bps)) + 5_000).div(10_000)
  end
end
