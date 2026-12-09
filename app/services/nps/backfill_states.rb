module Nps
  # One-off: gives everyone who already answered the survey (the old Slack link survey on main, or Orpheus) a cadence row (nps_states), so the
  # new 3-day clock starts from their last answer instead of treating them as new. `bin/rails nps:backfill_states` (a dry run unless
  # APPLY=1). Idempotent: it only moves `last_answered_at` forward, never touches a counter of a row that already exists, and a rerun
  # changes nothing. People who are not participants (staff, simulated players, testers) are skipped.
  module BackfillStates
    Result = Data.define(:applied, :to_create, :to_update, :unchanged)

    module_function

    def call(apply: false, now: Time.current)
      answers = NpsResponse.scored.group(:user_id).maximum(:answered_at) # only a score restarts the clock
      ids = User.analytics_included.where(id: answers.keys).pluck(:id)
      existing = NpsState.where(user_id: ids).index_by(&:user_id)
      counts = Hash.new(0)

      ids.each do |user_id|
        state = existing[user_id]
        answered = [ state&.last_answered_at, answers[user_id] ].compact.max
        kind = state.nil? ? :to_create : (state.last_answered_at == answered ? :unchanged : :to_update)
        counts[kind] += 1
        write(user_id, state, answered, now) if apply && kind != :unchanged
      end
      Result.new(applied: apply, to_create: counts[:to_create], to_update: counts[:to_update], unchanged: counts[:unchanged])
    end

    def write(user_id, state, answered, now)
      if state
        state.update!(last_answered_at: answered)
      else
        NpsState.create!(user_id: user_id, last_answered_at: answered, created_at: now, updated_at: now)
      end
    rescue ActiveRecord::RecordNotUnique
      nil # the person was given a row (an answer) while this ran; the next run moves it forward
    end
    private_class_method :write
  end
end
