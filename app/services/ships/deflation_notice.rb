module Ships
  # The words about the coin gradient and the "ship now" prompt, for the active project's unshipped time (the ship window). One place, so
  # the dashboard and the ship form say the same thing; every number comes from Game::Config and Coins::Conversion.
  #
  #   * `warning` (loud: an alert box) from `coins.ship_warning_hours` on, for EVERY ship, first or not. Shipping often keeps reviews quick.
  #     Where the project's gradient has started (a normal ship from the warning on) it also says what an hour earns now.
  #   * `note` (quiet): from an hour before the warning, "Ship before Nh"; during a first ship's taper, what an hour earns now (its warning
  #     does not say); past the floor, "You're at 8 coins an hour now."
  #
  # Nothing here is stored or paid: it only reads the config and the seconds.
  class DeflationNotice
    Result = Data.define(:warning, :notes)

    def self.call(seconds:, first_ship:, config: Game::Config.current) = new(seconds, first_ship, config).result

    def initialize(seconds, first_ship, config)
      @seconds = Integer(seconds)
      @first = first_ship ? true : false
      @config = config
    end

    def result
      Result.new(warning: warning, notes: notes)
    end

    private

    attr_reader :seconds, :config

    def first? = @first

    def start = config.deflation_start_for(first?)

    def full = config.deflation_full_for(first?)

    def warn_at = config.ship_warning_seconds

    def warning
      return if seconds < warn_at

      since = first? ? "on this project" : "since your last ship"
      lead = "Ship now! You've coded #{coded} #{since}"
      if first? && seconds < start
        "#{lead}. Shipping often keeps reviews quick, and from #{hours(start)} each hour earns less."
      elsif first?
        "#{lead}, and each hour from here earns less."
      elsif seconds < start
        "#{lead}. Shipping often keeps reviews quick, and from #{hours(start)} each hour earns less."
      elsif seconds < full
        "#{lead}, and each hour from here earns less (about #{rate} coins an hour, down to #{floor})."
      else
        "#{lead}, and each hour from here earns only #{floor} coins."
      end
    end

    def notes
      list = []
      list << "Ship before #{hours(warn_at)} #{first? ? 'to keep reviews quick' : "to keep the full #{config.coins_per_hour} coins an hour"}." if seconds >= warn_at - 3600 && seconds < warn_at
      if seconds > start && seconds < full
        list << "You're earning about #{rate} coins an hour now, easing to #{floor} by #{hours(full)}." if first?
      elsif seconds >= full
        list << "You're at #{floor} coins an hour now. Ship to reset to #{config.coins_per_hour}."
      end
      list
    end

    # What an hour coded right now earns, rounded to a whole coin (a half rounding up); display only.
    def rate = (Coins::Conversion.coins_per_hour_at(seconds, first_ship: first?, config: config) + Rational(1, 2)).floor

    # The floor rate; shown whole when it is, else to one decimal.
    def floor
      value = config.deflated_coins_per_hour
      value.denominator == 1 ? value.to_i : value.round(1).to_f
    end

    def hours(total_seconds)
      value = Rational(total_seconds, 3600)
      "#{value.denominator == 1 ? value.to_i : value.round(2).to_f}h"
    end

    # "5h" or "5h 12m", rounded down: never more than there is.
    def coded
      h, rest = seconds.divmod(3600)
      m = rest / 60
      m.zero? ? "#{h}h" : "#{h}h #{m}m"
    end
  end
end
