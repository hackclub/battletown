module Admin
  # /admin/nps (flag `nps`): the survey results and how it is running, for staff. The page shows aggregate numbers and the recent free-text
  # answers WITHOUT who wrote them, because free text can identify a teen. Seeing the author is a separate, explicit action (POST reveal)
  # that is written to the staff audit trail first (AdminAudit: who and which row, no content, no name).
  #
  # The score numbers (all answers, last 10 days, latest per person, the 14-day table) are read from the Unified YSWS DB, the base the program is
  # judged by (Nps::UnifiedStats); the free text, the cadence and the sync panel are Battletown's own.
  #
  # The two Airtable actions only change Battletown's own outbox (nps_airtable_pushes), never Airtable, and each writes its audit row in the
  # same transaction, before the change. The panels hold counts and ids: no person, no email, no answer text, no token.
  class NpsController < BaseController
    COMMENTS_SHOWN = 30
    VIEWS = %w[all latest 10d].freeze
    RESOLUTIONS = { "sent" => :resolve_as_sent!, "missing" => :resolve_as_missing! }.freeze

    def index
      @view = VIEWS.include?(params[:view]) ? params[:view] : "all"
      load_scores
      @answers = NpsResponse.with_free_text.newest_first.limit(COMMENTS_SHOWN).select(:id, :user_id, :score, :comment, :doing_well, :improve, :answered_at, :text_added_at, :source, :analytics_visit_id).to_a
      @origins = Nps::Origin.for(@answers)
      @origin_tally = Nps::Origin.tally(tally_scope)
      @retention_days = Nps::Config.current.comment_retention_days
      @cadence = Nps::AdminSummary.cadence
      @stages = Nps::AdminSummary.stages
      @staged_since = Nps::AdminSummary.staged_since
      @sync = Nps::AdminSummary.airtable
    end

    def reveal
      @answer = NpsResponse.with_free_text.find_by(id: params[:id]) or not_found
      AdminAudit.record!(actor: current_user, action: "nps_comment_author_viewed", subject: @answer)
      @author = @answer.user.display_name.presence || "No display name on file"
      @slack_id = @answer.user.slack_id.presence
    end

    # Every answer Airtable refused goes back in the queue (the push job tries each once more). Does nothing to Airtable itself.
    def airtable_retry
      requeued = NpsAirtablePush.transaction do
        AdminAudit.record!(actor: current_user, action: "nps_airtable_retry", subject: [ "nps_airtable_pushes", 0 ],
                           metadata: { failed: NpsAirtablePush.where(status: "failed").count })
        Nps::AirtablePush.retry_failed
      end
      redirect_to admin_nps_path, notice: (requeued.positive? ? "#{requeued} #{'answer'.pluralize(requeued)} back in the queue." : "Nothing was waiting to be retried."), status: :see_other
    end

    # A person looked in Airtable at an answer the push could not be sure about: "sent" (it is there, create nothing) or "missing" (it is
    # not, allow one more create). Only a row in `needs_review` can be settled.
    def airtable_resolve
      method = RESOLUTIONS.fetch(params[:outcome].to_s) { not_found }
      NpsAirtablePush.transaction do
        # Locked, so two staff members settling the same row cannot both act on it.
        push = NpsAirtablePush.where(status: "needs_review").lock.find_by(id: params[:id]) or not_found
        AdminAudit.record!(actor: current_user, action: "nps_airtable_resolve", subject: push, metadata: { outcome: params[:outcome].to_s })
        push.public_send(method)
      end
      redirect_to admin_nps_path, notice: (params[:outcome] == "sent" ? "Marked as already in Airtable." : "Queued for one more try."), status: :see_other
    end

    private

    # The entries behind the "where answers came from" tally: the same set the score figures count for the chosen view (measured people, entries
    # with a score), read from Battletown's own table.
    def tally_scope
      scope = Nps::Stats.measured.select(:id, :user_id, :source, :answered_at, :analytics_visit_id)
      case @view
      when "10d" then scope.where(answered_at: (Time.current - Nps::Stats::RECENT_DAYS.days)..)
      when "latest"
        scope.where(answered_at: (Time.current - Nps::Stats::LATEST_DAYS.days)..).reorder(:user_id, answered_at: :desc, id: :desc)
             .reselect("DISTINCT ON (nps_responses.user_id) nps_responses.id, nps_responses.user_id, nps_responses.source, nps_responses.answered_at, " \
                       "nps_responses.analytics_visit_id")
      else scope
      end
    end

    # The numbers come from the Unified YSWS DB (Nps::UnifiedStats, kept a few minutes by AdminCache, so a slow or failed read never holds the
    # page up and an old copy is served when Airtable is down). With no copy at all (no token, Airtable down on the first load) the page shows
    # Battletown's own figures and says so (@unified_error), so it is never empty.
    def load_scores
      entry = AdminCache.fetch(:nps_unified)
      snapshot = entry.value
      @unified = snapshot
      @unified_read_at = entry.computed_at
      @overall = case @view
      when "latest" then Nps::Stats.tally(snapshot.latest_per_person)
      when "10d" then snapshot.recent
      else snapshot.overall
      end
      @trend = snapshot.trend
    rescue Airtable::Error => error
      @unified = nil
      @unified_error = error.code
      @overall = case @view
      when "latest" then Nps::Stats.tally(Nps::Stats.latest_per_person)
      when "10d" then Nps::Stats.recent
      else Nps::Stats.overall
      end
      @trend = Nps::Stats.trend
    end
  end
end
