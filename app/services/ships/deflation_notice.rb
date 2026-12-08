module Ships
  # The words about the coin gradient and the "ship now" prompt, for the active project's unshipped time (the ship window). One place, so
  # the dashboard and the ship form say the same thing; every number comes from Game::Config and Coins::Conversion.
  #
  #   * `warning` (loud: an alert box) from an hour before `coins.ship_warning_hours` ("Ship in the next 45 minutes…") and from it on, for EVERY ship, first or not. Shipping often keeps reviews quick.
  #     Where the project's gradient has started (a normal ship from the warning on) it also says what an hour earns now.
  #   * `note` (quiet): from an hour before the warning, "Ship in the next hour…"; during a first ship's taper, what an hour earns now (its warning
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
      return soon if seconds >= warn_at - 3600 && seconds < warn_at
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

    # The hour before the warning hour: the same alert box, with how long is left.
    def soon
      return "Ship in #{time_left} to keep reviews quick." if first?

      "Ship in #{time_left} to get the full #{config.coins_per_hour} coins for every hour. Hours past #{hours(start)} earn less."
    end

    def notes
      list = []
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

    # The time until the warning hour: "the next hour", or "the next 45 minutes" (rounded up, so never less than there is).
    def time_left
      minutes = ((warn_at - seconds) / 60.0).ceil
      return "the next hour" if minutes >= 60

      "the next #{minutes} #{minutes == 1 ? 'minute' : 'minutes'}"
    end

    # "5h" or "5h 12m", rounded down: never more than there is.
    def coded
      h, rest = seconds.divmod(3600)
      m = rest / 60
      m.zero? ? "#{h}h" : "#{h}h #{m}m"
    end
  end
end
