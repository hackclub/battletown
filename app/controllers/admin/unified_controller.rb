module Admin
  # /admin/unified: how the push of approved ships to the Unified YSWS Projects DB is doing (UnifiedYsws::Push, flag `unified_airtable`). Staff
  # only (404 for everyone else, like every admin page), and shown whatever the flag says, so the owner can check the setup before switching it on.
  #
  # The two actions only change Battletown's own outbox (unified_airtable_pushes), never Airtable, and each writes its audit row in the same
  # transaction, before the change. The page holds counts, outbox ids and ship ids: no person, no email, no URL, no description, no token.
  class UnifiedController < BaseController
    RESOLUTIONS = { "pushed" => :resolve_as_pushed!, "missing" => :resolve_as_missing! }.freeze

    def show
      @sync = UnifiedYsws::AdminSummary.call
    end

    # Every ship Airtable refused goes back in the queue (the push tries each once more). Does nothing to Airtable itself.
    def retry_failed
      requeued = UnifiedAirtablePush.transaction do
        AdminAudit.record!(actor: current_user, action: "unified_airtable_retry", subject: [ "unified_airtable_pushes", 0 ],
                           metadata: { failed: UnifiedAirtablePush.where(status: "failed").count })
        UnifiedYsws::Push.retry_failed
      end
      redirect_to admin_unified_path, notice: (requeued.positive? ? "#{requeued} #{'ship'.pluralize(requeued)} back in the queue." : "Nothing was waiting to be retried."), status: :see_other
    end

    # A person looked in Airtable at a ship the push could not be sure about: "pushed" (it is there, create nothing) or "missing" (it is not, allow
    # one more try, which looks it up again first). Only a row in `needs_review` can be settled.
    def resolve
      method = RESOLUTIONS.fetch(params[:outcome].to_s) { not_found }
      UnifiedAirtablePush.transaction do
        # Locked, so two staff members settling the same row cannot both act on it.
        push = UnifiedAirtablePush.where(status: "needs_review").lock.find_by(id: params[:id]) or not_found
        AdminAudit.record!(actor: current_user, action: "unified_airtable_resolve", subject: push, metadata: { outcome: params[:outcome].to_s })
        push.public_send(method)
      end
      redirect_to admin_unified_path, notice: (params[:outcome] == "pushed" ? "Marked as already in Airtable." : "Queued for one more try."), status: :see_other
    end
  end
end
