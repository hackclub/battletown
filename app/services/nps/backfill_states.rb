module Nps
  # One-off: gives everyone who already answered the survey, or was already sent the Slack DM, a cadence row (nps_states), so the new
  # 3-day clock starts from what really happened instead of treating them as new. `bin/rails nps:backfill_states` (a dry run unless
  # APPLY=1). Idempotent: it only moves `last_answered_at` and `last_dm_sent_at` forward, never touches a counter of a row that already
  # exists, and a rerun changes nothing. People who are not participants (staff, simulated players, testers) are skipped.
  #
  # A new row also gets `dms_unanswered_in_a_row`: the DMs sent after the person's last answer, the same "ignored DMs" the DM cap counts.
  module BackfillStates
    Result = Data.define(:applied, :to_create, :to_update, :unchanged)

    module_function

    def call(apply: false, now: Time.current)
      answers = NpsResponse.group(:user_id).maximum(:answered_at)
      dms = Notification.where(kind: "nps_prompt", status: "sent").where.not(sent_at: nil).pluck(:user_id, :sent_at).group_by(&:first)
      ids = User.analytics_included.where(id: answers.keys | dms.keys).pluck(:id)
      existing = NpsState.where(user_id: ids).index_by(&:user_id)
      counts = Hash.new(0)

      ids.each do |user_id|
        answered = answers[user_id]
        sent = (dms[user_id] || []).map(&:last)
        state = existing[user_id]
        last_dm = sent.max
        attrs = { last_answered_at: [ state&.last_answered_at, answered ].compact.max, last_dm_sent_at: [ state&.last_dm_sent_at, last_dm ].compact.max }
        kind = state.nil? ? :to_create : (attrs.any? { |column, value| state[column] != value } ? :to_update : :unchanged)
        counts[kind] += 1
        write(user_id, state, attrs, sent, answered, now) if apply && kind != :unchanged
      end
      Result.new(applied: apply, to_create: counts[:to_create], to_update: counts[:to_update], unchanged: counts[:unchanged])
    end

    def write(user_id, state, attrs, sent, answered, now)
      if state
        state.update!(attrs)
      else
        unanswered = answered ? sent.count { |time| time > answered } : sent.size
        NpsState.create!(attrs.merge(user_id: user_id, dms_unanswered_in_a_row: unanswered, created_at: now, updated_at: now))
      end
    rescue ActiveRecord::RecordNotUnique
      nil # the person was given a row (a page view) while this ran; the next run moves it forward
    end
    private_class_method :write
  end
end
