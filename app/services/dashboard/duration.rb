module Dashboard
  # A length of time in plain words for the dashboard: "2 hours 5 minutes", "1 hour", "less than a minute". Whole hours and minutes, rounded
  # down, so it never promises more time than there is. (It used to live on the boss card; the boss stage speaks in HP now.)
  module Duration
    module_function

    def human(seconds)
      hours, rest = seconds.divmod(3600)
      minutes = rest / 60
      return "less than a minute" if hours.zero? && minutes.zero?

      [ (pluralize(hours, "hour") if hours.positive?), (pluralize(minutes, "minute") if minutes.positive?) ].compact.join(" ")
    end

    # The short form for a cell or a mark: "1h 15m", "1h", "31m", "0m". Whole minutes, rounded down, never below zero. `pad: true` writes the minutes of a longer time
    # with two digits ("2h 05m").
    def compact(seconds, pad: false)
      hours, rest = [ seconds.to_i, 0 ].max.divmod(3600)
      minutes = rest / 60
      if hours.zero? then "#{minutes}m"
      elsif minutes.zero? then "#{hours}h"
      else "#{hours}h #{format(pad ? '%02d' : '%d', minutes)}m"
      end
    end

    def pluralize(count, word) = "#{count} #{word}#{'s' unless count == 1}"
  end
end
