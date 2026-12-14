module UnifiedYsws
  # The numbers on /admin/unified: the outbox of the push of approved ships to the YSWS submission base (unified_airtable_pushes) and its health.
  # COUNTS, CODES AND IDS ONLY: no person, no name, email, birthday or address, no URL, no description, no token. No network call, ever: the page
  # must not depend on Airtable or Hack Club Auth.
  module AdminSummary
    # How many rows the page lists for a person to look at (outbox ids, ship ids, ages and codes only).
    ROWS_SHOWN = 20
    # Submission fields no row ever fills, and why (the alternate tracking method is filled only when a ship counted Lapse time) (the PR and docs/unified-airtable-setup.md say more).
    NEVER_FILLED = {
      "GitHub Username" => "Hack Club Auth has no GitHub username, and the repo's owner may be somebody else",
      "Justification - Specific Technical Features" => "filled from the reviewer's technical features box once its field id is set (never for ships approved before that box existed)"
    }.freeze

    Row = Data.define(:id, :ship_id, :age, :error_code, :attempts)
    Sync = Data.define(:flag_on, :token, :configured, :blanks, :allow_incomplete, :tick_submit, :never_filled, :counts, :in_flight, :oldest_pending_age,
                       :last_pushed_at, :last_error_code, :awaiting_codes, :eligibility_codes, :review_codes, :halt_reason, :halt_since, :review_rows, :failed_rows) do
      def attention? = counts.fetch(:failed).positive? || counts.fetch(:needs_review).positive? || halt_reason.present? || !configured
    end

    module_function

    def call(now: Time.current, config: ::Airtable::SubmissionConfig.current)
      counts = UnifiedYsws::Push.counts
      health = UnifiedYsws::Push.health
      oldest = UnifiedAirtablePush.where(status: UnifiedAirtablePush::WAITING).minimum(:created_at)
      Sync.new(
        flag_on: UnifiedYsws::Push.enabled?, token: ::Airtable::Client.token?, configured: config.configured?, blanks: config.blanks,
        allow_incomplete: config.allow_incomplete, tick_submit: config.tick_submit, never_filled: NEVER_FILLED, counts: counts.slice(*UnifiedAirtablePush::STATUSES.map(&:to_sym)),
        in_flight: counts.fetch(:in_flight), oldest_pending_age: oldest && (now - oldest),
        last_pushed_at: UnifiedAirtablePush.where(status: "pushed").maximum(:pushed_at),
        last_error_code: UnifiedAirtablePush.where.not(last_error_code: nil).where(status: %w[pending failed]).order(updated_at: :desc, id: :desc).pick(:last_error_code),
        awaiting_codes: UnifiedAirtablePush.where(status: "awaiting_signin").group(:last_error_code).count,
        eligibility_codes: UnifiedAirtablePush.where(status: "awaiting_eligibility").group(:last_error_code).count,
        review_codes: UnifiedAirtablePush.where(status: "needs_review").group(:last_error_code).count,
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
