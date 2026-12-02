module Nps
  # The numbers on /admin/nps besides the scores (flag `nps`): how the survey cadence is going and how the Airtable push is doing. COUNTS ONLY.
  # No person, no email, no free text, no token and no time of day for anyone: everything here is a total, a setting or the age of a queue.
  #
  # - `cadence`: the settings in force, who is due right now (split by "on the platform", which decides the channel), and what happened
  #   in the last WEEK_DAYS days (Orpheus shown, Slack DMs, answers by channel, dismissals). Reads nps_states, nps_responses, notifications and
  #   analytics_events. "Due now" runs Nps::Cadence over every onboarded participant in batches of BATCH, once per page view of a staff page.
  # - `airtable`: the outbox of the push (nps_airtable_pushes) and its health. No network call, ever: the page must not depend on Airtable.
  module AdminSummary
    WEEK_DAYS = 7
    BATCH = 500
    # How many rows the sync panel lists for a person to look at (ids and ages only).
    ROWS_SHOWN = 20
    FLAGS = %i[nps nps_prompt nps_airtable].freeze

    Cadence = Data.define(:interval_days, :backoff_interval_days, :presence_hours, :flags, :participants, :due_on_platform, :due_off_platform,
                          :at_dm_cap, :on_backoff, :dm_unanswered, :orpheus_shown, :dms_queued, :dms_sent, :dms_cancelled_on_platform,
                          :dms_skipped_cap, :answered_by_source, :dismissed) do
      def due_now = due_on_platform + due_off_platform
      def answered = answered_by_source.values.sum
      def prompted = orpheus_shown + dms_sent

      # Answers over prompts shown, as a whole percentage; nil when nothing was shown. Not a strict rate: an answer can belong to a prompt
      # shown before the week began.
      def answer_percent = prompted.zero? ? nil : (answered * 100.0 / prompted).round
    end

    # `marker` is the random tag written into the Airtable row's Tags, the thing a person searches for there; it says nothing about anyone.
    Row = Data.define(:id, :status, :age, :error_code, :attempts, :marker)
    Sync = Data.define(:flag_on, :token, :configured, :gaps, :counts, :in_flight, :oldest_pending_age, :last_sent_at, :last_error_code,
                       :halt_reason, :halt_since, :review_rows, :failed_rows) do
      def attention? = counts.fetch(:failed).positive? || counts.fetch(:needs_review).positive? || halt_reason.present?
    end

    module_function

    def cadence(now: Time.current, config: Config.current)
      week_start = now - WEEK_DAYS.days
      people = people_now(now, config)
      Cadence.new(
        interval_days: config.interval_days, backoff_interval_days: config.backoff_interval_days, presence_hours: config.presence_hours,
        flags: FLAGS.index_with { |name| Features.enabled?(name) },
        participants: people[:participants], due_on_platform: people[:due_on_platform], due_off_platform: people[:due_off_platform],
        at_dm_cap: people[:at_dm_cap], on_backoff: people[:on_backoff], dm_unanswered: people[:dm_unanswered],
        orpheus_shown: events("nps_prompt_shown", week_start).where("props->>'channel' = 'orpheus'").count,
        dms_queued: dms.where(created_at: week_start..).count,
        dms_sent: dms.where(status: "sent", sent_at: week_start..).count,
        dms_cancelled_on_platform: dms.where(status: "cancelled", last_error_code: "on_platform", updated_at: week_start..).count,
        dms_skipped_cap: events("nps_dm_skipped", week_start).where("props->>'reason' = 'dm_cap'").count,
        answered_by_source: NpsResponse::SOURCES.index_with(0).merge(Stats.measured.where(answered_at: week_start..).group(:source).count),
        dismissed: events("nps_prompt_dismissed", week_start).count
      )
    end

    def airtable(now: Time.current, config: ::Airtable::Config.current)
      counts = Nps::AirtablePush.counts
      health = Nps::AirtablePush.health
      oldest = NpsAirtablePush.pending.minimum(:created_at)
      Sync.new(
        flag_on: Nps::AirtablePush.enabled?, token: ::Airtable::Client.token?, configured: config.base_id.present? && config.table_id.present?,
        gaps: config.gaps, counts: counts.slice(*NpsAirtablePush::STATUSES.map(&:to_sym)), in_flight: counts.fetch(:in_flight),
        oldest_pending_age: oldest && (now - oldest), last_sent_at: NpsAirtablePush.where(status: "sent").maximum(:sent_at),
        last_error_code: NpsAirtablePush.where.not(last_error_code: nil).order(updated_at: :desc, id: :desc).pick(:last_error_code),
        halt_reason: health&.reason, halt_since: health&.since,
        review_rows: rows("needs_review", now, config), failed_rows: rows("failed", now, config)
      )
    end

    # True when the push needs a person: a row Airtable refused, a row nobody can settle without looking, or a halt (no token included
    # while the flags are on). The red dot on the staff dashboard. Two cheap queries, no network.
    def airtable_attention?
      Nps::AirtablePush.health.present? || NpsAirtablePush.where(status: %w[failed needs_review]).exists?
    end

    def events(name, since) = AnalyticsEvent.where(name: name, occurred_at: since..)

    def dms = Notification.where(kind: "nps_prompt")

    def rows(status, now, config)
      NpsAirtablePush.where(status: status).order(:id).limit(ROWS_SHOWN)
                     .pluck(:id, :created_at, :last_error_code, :attempts, :push_key)
                     .map do |id, created, code, attempts, key|
        Row.new(id: id, status: status, age: now - created, error_code: code, attempts: attempts, marker: "#{config.marker_prefix}#{key}")
      end
    end

    # One pass over the people who can be asked: who is due (and where they are), who has reached the DM stop and who is on the long wait.
    def people_now(now, config)
      tally = Hash.new(0)
      User.analytics_included.where.not(onboarded_at: nil).find_in_batches(batch_size: BATCH) do |users|
        states = NpsState.where(user_id: users.map(&:id)).index_by(&:user_id)
        users.each do |user|
          state = states[user.id]
          tally[:participants] += 1
          verdict = Nps::Cadence.verdict(user, state: state, now: now, config: config)
          tally[verdict.on_platform ? :due_on_platform : :due_off_platform] += 1 if verdict.due?
          next unless state

          tally[:at_dm_cap] += 1 if state.dms_unanswered_in_a_row >= config.max_dms_without_answer
          tally[:on_backoff] += 1 if state.dismissals_in_a_row >= config.dismiss_backoff_after
          tally[:dm_unanswered] += 1 if state.dms_unanswered_in_a_row.positive?
        end
      end
      tally
    end
    private_class_method :events, :dms, :rows, :people_now
  end
end
