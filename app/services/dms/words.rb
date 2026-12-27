module Dms
  # Small grammar helpers for DM copy, so a message never says "a 8.3% bonus" or "1 minutes". The copy holds the whole phrase as one variable
  # ({next_bonus_text} is "an 8.3%", {minutes_text} is "1 minute"), so an editor writes "worth {next_bonus_text} bonus" and it is right for every number.
  module Words
    module_function

    # "a" or "an" for the way `text` is SAID. For a number that is its first word: "an 8", "an 8.3%", "an 80", "an 800", "an 8,000", "an 11", "an 11.7%", "an 18",
    # "an 11,000", but "a 10", "a 12.5%", "a 110", "a 180", "a 1,800". Anything else goes by its first letter (a vowel takes "an").
    def article(text)
      text = text.to_s.strip
      digits = text[/\A[\d,]+/]
      return (spoken_with_vowel?(digits.delete(",")) ? "an" : "a") if digits.present?

      text.match?(/\A[aeiou]/i) ? "an" : "a"
    end

    # "an 8.3%": the text with its article in front.
    def with_article(text) = "#{article(text)} #{text}"

    # "1 minute", "20 minutes", "1,200 coins": the count (with thousands separators) and its noun, singular only for exactly one.
    def count(number, singular, plural = singular.pluralize)
      "#{ActiveSupport::NumberHelper.number_to_delimited(number)} #{number == 1 ? singular : plural}"
    end

    # True when the number's first spoken word starts with a vowel: eight..., eighty..., eleven..., eighteen... ("eight hundred", "eight thousand", "eleven thousand").
    # Every other number starts with a consonant sound (one, two, three, four, five, six, seven, nine, ten, twelve ... ).
    def spoken_with_vowel?(digits)
      return true if digits.start_with?("8")

      # Two digits ("11", "18") and then whole thousands ("11,000", "18,000,000") are spoken eleven / eighteen; with other lengths the first word is "one".
      digits.length % 3 == 2 && %w[11 18].include?(digits[0, 2])
    end
    private_class_method :spoken_with_vowel?
  end
end
