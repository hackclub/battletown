module UnifiedYsws
  # The numbers on /admin/unified: the outbox of the push of approved ships to the Unified YSWS Projects DB (unified_airtable_pushes) and its
  # health. COUNTS AND IDS ONLY: no person, no email, no URL, no description, no token. No network call, ever: the page must not depend on Airtable.
  module AdminSummary
    # How many rows the page lists for a person to look at (outbox ids, ages and codes only).
    ROWS_SHOWN = 20

    Row = Data.define(:id, :ship_id, :age, :error_code, :attempts)
    Sync = Data.define(:flag_on, :token, :configured, :gaps, :not_held, :counts, :in_flight, :oldest_pending_age, :last_pushed_at, :last_error_code,
                       :halt_reason, :halt_since, :review_rows, :failed_rows) do
      def attention? = counts.fetch(:failed).positive? || counts.fetch(:needs_review).positive? || halt_reason.present?
    end

    module_function

    def call(now: Time.current, config: ::Airtable::UnifiedConfig.current)
      counts = UnifiedYsws::Push.counts
      health = UnifiedYsws::Push.health
      oldest = UnifiedAirtablePush.pending.minimum(:created_at)
      Sync.new(
        flag_on: UnifiedYsws::Push.enabled?, token: ::Airtable::Client.token?, configured: config.base_id.present? && config.table_id.present?,
        gaps: config.gaps, not_held: ::Airtable::UnifiedConfig::NOT_HELD, counts: counts.slice(*UnifiedAirtablePush::STATUSES.map(&:to_sym)),
        in_flight: counts.fetch(:in_flight), oldest_pending_age: oldest && (now - oldest),
        last_pushed_at: UnifiedAirtablePush.where(status: "pushed").maximum(:pushed_at),
        last_error_code: UnifiedAirtablePush.where.not(last_error_code: nil).where.not(status: "skipped").order(updated_at: :desc, id: :desc).pick(:last_error_code),
        halt_reason: health&.reason, halt_since: health&.since,
        review_rows: rows("needs_review", now), failed_rows: rows("failed", now)
      )
    end

    def rows(status, now)
      UnifiedAirtablePush.where(status: status).order(:id).limit(ROWS_SHOWN)
                         .pluck(:id, :ship_id, :created_at, :last_error_code, :attempts)
                         .map { |id, ship_id, created, code, attempts| Row.new(id: id, ship_id: ship_id, age: now - created, error_code: code, attempts: attempts) }
    end
  end
end
