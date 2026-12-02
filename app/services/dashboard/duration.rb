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

    def pluralize(count, word) = "#{count} #{word}#{'s' unless count == 1}"
  end
end
