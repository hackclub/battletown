module Teams
  # The pure maths of the team bonus: no database, no clock, no flag, integers only.
  #
  # A date earns the bonus for the earner when at least ONE OTHER teammate coded at least `threshold` seconds on that local
  # date (Hours::Totals rules: counted hours only, so dates before that teammate signed up never match) AND both people had
  # been in the team for the whole date: a person is "in for" a date when they joined at or before the start of that date in
  # their own time zone (joining at 15:00 on the 10th counts from the 11th). Each person uses their own local date, so a
  # crew spread over time zones is approximate (a teammate's 23:30 can fall on a different calendar day for the earner).
  #
  # The bonus on those dates is `bps` of each date's base coins (ship approval's allocation of the approved seconds to
  # dates, with the deflation gradient, exactly as Coins::ShipPayout does it), summed exactly and rounded once DOWN to a whole coin, like
  # every bonus row (Coins::Conversion.floor_units_to_coins): floor(sum of base coins of matched dates x bps / 10000). It is paid
  # after approval, so it is floored on its own and the ship's bonuses together never pass the exact bonus. It adds to the base
  # coins, the streak bonus and the quests and is never multiplied by any of them: it is its own ledger row.
  module Bonus
    # One person's side of the maths. `zone` is an ActiveSupport::TimeZone, `seconds_by_date` { Date => counted seconds }.
    Member = Data.define(:joined_at, :zone, :seconds_by_date) do
      def in_for?(date) = joined_at <= date.in_time_zone(zone)

      def coded?(date, threshold) = seconds_by_date.fetch(date, 0) >= threshold
    end

    Result = Data.define(:bonus_coins, :matched_dates)

    module_function

    # The dates (sorted) on which `earner` is matched by at least one of `teammates`.
    def matched_dates(dates:, earner:, teammates:, threshold:)
      Array(dates).map(&:to_date).uniq.sort.select do |date|
        earner.in_for?(date) && teammates.any? { |mate| mate.in_for?(date) && mate.coded?(date, threshold) }
      end
    end

    # Bonus coins for an approved ship. `coded_seconds_by_date` is the ship's own snapshot ({ Date => seconds });
    # `matched_dates` the dates the bonus applies to (see .matched_dates).
    def coins(approved_seconds:, coded_seconds_by_date:, matched_dates:, bps:, first_ship: false, deflating_dates: nil, game_config: Game::Config.current)
      return 0 if matched_dates.empty? || bps.zero? || approved_seconds.zero?

      payout = Coins::ShipPayout.call(approved_seconds: approved_seconds, coded_seconds_by_date: coded_seconds_by_date, first_ship: first_ship, deflating_dates: deflating_dates, config: game_config)
      wanted = matched_dates.to_set
      weighted = payout.per_date.sum do |date, row|
        wanted.include?(date) ? Coins::Conversion.units_for_span(row[:counted_before_seconds], row[:allocated_seconds], first_ship: first_ship, deflate: row[:deflates], config: game_config) * bps : 0
      end
      Coins::Conversion.floor_units_to_coins(weighted, scale: 10_000)
    end

    def call(approved_seconds:, coded_seconds_by_date:, earner:, teammates:, threshold:, bps:, eligible_dates: nil, first_ship: false, deflating_dates: nil, game_config: Game::Config.current)
      dates = coded_seconds_by_date.keys
      dates &= eligible_dates.to_a if eligible_dates
      matched = matched_dates(dates: dates, earner: earner, teammates: teammates, threshold: threshold)
      Result.new(bonus_coins: coins(approved_seconds: approved_seconds, coded_seconds_by_date: coded_seconds_by_date, matched_dates: matched, bps: bps, first_ship: first_ship, deflating_dates: deflating_dates,
                                    game_config: game_config), matched_dates: matched)
    end
  end
end
