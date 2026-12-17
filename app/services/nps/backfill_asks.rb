module Nps
  # One-off, for the day staged timing goes live (docs/nps-timing-plan-2026-12-15.md): opens the asks that players who are already past a threshold
  # would have had, and counts what they already told us.
  #
  #   played   for every participant at the "played" threshold: an open ask, unless they have already answered the survey, in which case their
  #            last answer counts as that ask (closed as answered, at the time of that answer). A "played" ask that is already open is closed the
  #            same way only when that answer came at or after the ask opened; an answer from before it is not an answer to it, so it stays open.
  #   stuck    for every participant at the "stuck" threshold who has submitted no ship: an open ask.
  #
  # `bin/rails nps:backfill_asks` is a dry run unless APPLY=1, like the other NPS backfills. Safe to repeat: each stage is one row per person (unique
  # index), a row that exists is only ever closed, never reopened, a genuine open ask is left alone, and a second run finds nothing to do. Counts only: no name, email or id is returned
  # or printed. Staff, simulated players and testers (not Nps::Eligibility.participant?) are skipped. Run it once, before turning `nps_stages` on.
  module BackfillAsks
    Result = Data.define(:applied, :participants, :played_opened, :played_closed_as_answered, :stuck_opened, :unchanged)

    BATCH = 500

    module_function

    def call(apply: false, now: Time.current, config: Config.current)
      counts = Hash.new(0)
      User.analytics_included.where.not(onboarded_at: nil).in_batches(of: BATCH) do |batch|
        ids = batch.pluck(:id)
        asks = NpsAsk.where(user_id: ids, stage: Asks::HOURS_STAGES).group_by(&:user_id)
        answered = NpsResponse.scored.where(user_id: ids).group(:user_id).maximum(:answered_at)
        batch.each do |user|
          next unless Eligibility.participant?(user)

          counts[:participants] += 1
          changes = one(user, asks.fetch(user.id, []).index_by(&:stage), answered[user.id], now, config, apply)
          changes.each { |kind| counts[kind] += 1 }
          counts[:unchanged] += 1 if changes.empty?
        end
      end
      Result.new(applied: apply, participants: counts[:participants], played_opened: counts[:played_opened],
                 played_closed_as_answered: counts[:played_closed_as_answered], stuck_opened: counts[:stuck_opened], unchanged: counts[:unchanged])
    end

    # The changes for one person, as the counters they add to; written when `apply`.
    def one(user, asks, last_answer, now, config, apply)
      played = asks["played"]
      stuck = asks["stuck"]
      changes = []
      progress = Asks.progress(user) if played.nil? || stuck.nil?

      if played.nil? && met_played?(progress, config)
        changes << (last_answer ? :played_closed_as_answered : :played_opened)
        write_played(user, last_answer, now) if apply
      elsif played&.open? && last_answer && last_answer >= played.opened_at
        changes << :played_closed_as_answered
        Asks.close!(played, "answered", now: last_answer) if apply
      end

      if stuck.nil? && progress.seconds >= config.stuck_seconds && !Asks.shipped?(user)
        changes << :stuck_opened
        Asks.open!(user, "stuck", now: now) if apply
      end
      changes
    end
    private_class_method :one

    def met_played?(progress, config) = progress.seconds >= config.played_seconds && progress.dates >= config.played_dates
    private_class_method :met_played?

    def write_played(user, last_answer, now)
      ask = Asks.open!(user, "played", now: last_answer || now)
      Asks.close!(ask, "answered", now: last_answer) if ask && last_answer
    end
    private_class_method :write_played
  end
end
