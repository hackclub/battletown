module ShopItems
  # What shop items cost Hack Club (config/shop_costs.yml), for staff only: players only ever see coins.
  #
  # Each item has at most one landed cost per region (ShopItemCost, US cents). The BLENDED cost is the cost a buyer is expected to
  # cost on average: the regions' costs weighted by the fixed share of buyers there (`weights`), leaving out regions with no cost and
  # weighting the others up. The suggested coin price is that blend at the item's dollars-an-hour target (higher value or normal) at
  # the base rate, rounded UP to a whole coin, so the base rate never pays more than the target:
  #
  #   blend = ShopItems::Costs.blend(item)       # => Blend (nil when the item has no costs)
  #   blend.cents                                 # => 8381 ($83.81)
  #   ShopItems::Costs.suggested_coins(item)      # => 210 (at 400 cents an hour and 10 coins an hour)
  #   ShopItems::Costs.region_for("DE")           # => "EU"
  #
  # Integers only: cents, coins, weights. Nothing here writes.
  module Costs
    Config = Data.define(:regions, :countries, :weights, :normal_cents_per_hour, :higher_value_cents_per_hour, :higher_value_from_cents) do
      def self.current
        @current ||= from_hash(Rails.application.config_for(:shop_costs))
      end

      def self.reset!
        @current = nil
      end

      def self.from_hash(raw)
        regions = Array(raw.fetch(:regions)).map(&:to_s)
        raise ArgumentError, "shop_costs.yml: regions must include ROW (every country not listed anywhere)" unless regions.include?("ROW")

        countries = raw.fetch(:countries).to_h { |region, codes| [ region.to_s, Array(codes).map(&:to_s) ] }
        unknown = countries.keys - regions
        raise ArgumentError, "shop_costs.yml: countries names regions that are not in `regions`: #{unknown.join(', ')}" if unknown.any?
        bad = countries.values.flatten.grep_v(/\A[A-Z]{2}\z/)
        raise ArgumentError, "shop_costs.yml: #{bad.join(', ')} are not two-letter country codes" if bad.any?
        twice = countries.values.flatten.tally.select { |_, count| count > 1 }.keys
        raise ArgumentError, "shop_costs.yml: #{twice.join(', ')} are in more than one region" if twice.any?

        weights = raw.fetch(:weights).to_h { |region, weight| [ region.to_s, Integer(weight.to_s, 10) ] }
        raise ArgumentError, "shop_costs.yml: weights must give every region a whole number of 0 or more" unless weights.keys.sort == regions.sort && weights.values.none?(&:negative?)

        targets = raw.fetch(:target_cents_per_hour)
        config = new(regions: regions.freeze, countries: countries.freeze, weights: weights.freeze,
                     normal_cents_per_hour: Integer(targets.fetch(:normal).to_s, 10), higher_value_cents_per_hour: Integer(targets.fetch(:higher_value).to_s, 10),
                     higher_value_from_cents: Integer(raw.fetch(:higher_value_from_cents).to_s, 10))
        raise ArgumentError, "shop_costs.yml: target_cents_per_hour must be positive" unless config.normal_cents_per_hour.positive? && config.higher_value_cents_per_hour.positive?

        config
      end

      # The region of a country: the one that lists it, a region named after it (US, CA, AU, IN), else ROW.
      def region_for(country)
        code = country.to_s.upcase
        countries.find { |_, codes| codes.include?(code) }&.first || (regions.include?(code) ? code : "ROW")
      end

      def target_cents_per_hour(higher_value) = higher_value ? higher_value_cents_per_hour : normal_cents_per_hour
    end

    # `cents` is the blended cost; `regions` the regions it rests on (with a cost and a weight above 0), out of `regions_total`.
    Blend = Data.define(:cents, :regions, :regions_total) do
      def complete? = regions.size == regions_total
    end

    module_function

    def region_for(country, config: Config.current) = config.region_for(country)

    # The blended cost of an item from its cost rows (pass `costs` to skip the query): nil when no region with a weight has a cost.
    # Rounded once, to the nearest cent, a half rounding up.
    def blend(item, costs: item.costs.to_a, config: Config.current)
      known = costs.select { |cost| config.weights.fetch(cost.region, 0).positive? }
      return if known.empty?

      weight = known.sum { |cost| config.weights.fetch(cost.region) }
      cents = (known.sum { |cost| cost.cost_cents * config.weights.fetch(cost.region) } * 2 + weight).div(weight * 2)
      Blend.new(cents: cents, regions: config.regions & known.map(&:region), regions_total: config.regions.count { |region| config.weights.fetch(region).positive? })
    end

    # Coins for a blended cost at the item's target, rounded up. Nil without a blend.
    def suggested_coins(item, blend: blend(item), config: Config.current, game: Game::Config.current)
      return unless blend

      target = config.target_cents_per_hour(item.higher_value)
      (blend.cents * game.coins_per_hour + target - 1).div(target)
    end

    # What an approved hour is worth in cents at the item's current price, at the base rate: the blend over the hours the price takes.
    # Nil without a blend or a price.
    def cents_per_hour(item, blend: blend(item), game: Game::Config.current)
      return unless blend && item.coins.to_i.positive?

      (blend.cents * game.coins_per_hour * 2 + item.coins).div(item.coins * 2)
    end

    # The same with every bonus a ship can carry (coins.max_total_bonus_percent): the most an hour can be worth.
    def max_cents_per_hour(item, blend: blend(item), game: Game::Config.current)
      base = cents_per_hour(item, blend: blend, game: game)
      base && (base * (10_000 + game.max_total_bonus_bps) * 2 + 10_000).div(20_000)
    end

    # Whether the blend says the item should be higher value (only a suggestion: staff tick the box).
    def suggests_higher_value?(blend, config: Config.current) = blend.present? && blend.cents > config.higher_value_from_cents
  end
end
