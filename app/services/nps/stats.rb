module Nps
  # The Net Promoter Score maths, for the staff page. Promoters score 9 or 10, detractors 1 to 6 (and 0, which only older answers have), passives 7 or 8.
  # NPS = (promoters - detractors) / responses, as a percentage rounded to a whole number (halves away from zero),
  # so it runs from -100 to 100. With no responses there is no NPS (nil), never zero. By default only answers from people who
  # are measured count (not staff, simulated players or listed testers: User.analytics_included), and only entries with a score (written
  # feedback without one, from the /feedback page, is not an answer to the question).
  module Stats
    TREND_DAYS = 14
    LATEST_DAYS = 30
    RECENT_DAYS = 10
    Tally = Data.define(:promoters, :passives, :detractors) do
      def responses = promoters + passives + detractors

      # Whole-number percentage, or nil when nobody answered.
      def nps
        return nil if responses.zero?

        (Rational((promoters - detractors) * 100, responses)).round
      end
    end
    Day = Data.define(:date, :tally)

    module_function

    def tally(scores)
      scores = scores.to_a
      Tally.new(promoters: scores.count { |score| score >= 9 }, passives: scores.count { |score| score.between?(7, 8) },
                detractors: scores.count { |score| score <= 6 })
    end

    def measured = NpsResponse.scored.where(user_id: User.analytics_included.select(:id))

    def overall(scope = measured) = tally(scope.pluck(:score))

    # Every answer from the last RECENT_DAYS days, as a Tally (one person can count more than once, as in the all-time view).
    def recent(now: Time.current, scope: measured, days: RECENT_DAYS) = tally(scope.where(answered_at: (now - days.days)..).pluck(:score))

    # One score per person: their newest answer in the last LATEST_DAYS days. People are asked every few days, so counting every answer
    # lets the most active players outweigh everyone else; this view counts each person once.
    def latest_per_person(now: Time.current, scope: measured, days: LATEST_DAYS)
      scope.where(answered_at: (now - days.days)..).order(:user_id, answered_at: :desc, id: :desc)
           .select("DISTINCT ON (user_id) score").map(&:score)
    end

    # One Day per UTC date for the last TREND_DAYS days, newest last, empty days included.
    def trend(now: Time.current, scope: measured)
      today = now.utc.to_date
      from = today - (TREND_DAYS - 1)
      scores = scope.where(answered_at: from.beginning_of_day.utc..).pluck(:answered_at, :score).group_by { |time, _| time.utc.to_date }
      (from..today).map { |date| Day.new(date: date, tally: tally((scores[date] || []).map(&:last))) }
    end
  end
end
