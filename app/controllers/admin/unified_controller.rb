module Admin
  # /admin/unified: how the push of approved ships to the Unified YSWS Projects DB is doing (UnifiedYsws::Push, flag `unified_airtable`). Staff
  # only (404 for everyone else, like every admin page), and shown whatever the flag says, so the owner can check the setup before switching it on.
  #
  # The two actions only change Battletown's own outbox (unified_airtable_pushes), never Airtable, and each writes its audit row in the same
  # transaction, before the change. The page holds counts, outbox ids and ship ids: no person, no email, no URL, no description, no token.
  class UnifiedController < BaseController
    OVERRIDE_KEY = "double_claim".freeze
    RESOLUTIONS = { "pushed" => :resolve_as_pushed!, "missing" => :resolve_as_missing! }.freeze

    def show
      @sync = UnifiedYsws::AdminSummary.call
    end

    # Every failed ship goes back in the queue (the push tries each once more). Does nothing to Airtable itself.
    def retry_failed
      requeued = UnifiedAirtablePush.transaction do
        AdminAudit.record!(actor: current_user, action: "unified_airtable_retry", subject: [ "unified_airtable_pushes", 0 ],
                           metadata: { failed: UnifiedAirtablePush.where(status: "failed").count })
        UnifiedYsws::Push.retry_failed
      end
      redirect_to admin_unified_path, notice: (requeued.positive? ? "#{requeued} #{'ship'.pluralize(requeued)} back in the queue." : "Nothing was waiting to be retried."), status: :see_other
    end

    # A person settles a row that needs one: "pushed" (it is in Airtable: create nothing) or "missing" ("Try again": one more try). A try never
    # creates blindly: a ship a create was ever sent for keeps `create_attempted_at`, so the push looks it up by its exact Ship ID first and creates
    # only when nothing is there (UnifiedYsws::Push#adopted?). Only a row in `needs_review` can be settled.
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

    # A row parked as `possible_double_claim` (the Unified YSWS DB holds another program's record for the same work) leaves only with a typed reason, as the
    # approval would have needed: it is kept as the ship's `double_claim` reason, audited like any approval reason, and the row goes back in the queue, so the
    # push sends it with the facts and "Reviewer's reason for approving: ...". Any other row, or a reason that is blank or too long, changes nothing.
    def send_with_reason
      reason = params[:reason].is_a?(String) ? params[:reason].squish : ""
      return back_with(alert: "Type a reason for sending it anyway.") if reason.empty?
      return back_with(alert: "The reason can be at most #{Ships::ApprovalBlockers::REASON_MAX} characters.") if reason.length > Ships::ApprovalBlockers::REASON_MAX

      UnifiedAirtablePush.transaction do
        push = UnifiedAirtablePush.where(status: "needs_review", last_error_code: "possible_double_claim").lock.find_by(id: params[:id]) or not_found
        ship = Ship.lock.find(push.ship_id)
        ship.update_columns(approval_overrides: ship.approval_overrides.to_h.merge(OVERRIDE_KEY => reason))
        AdminAudit.record!(actor: current_user, action: "ship_approval_overridden", subject: ship, metadata: Ships::ApprovalBlockers.audit_metadata(ship))
        push.resolve_as_missing!
      end
      redirect_to admin_unified_path, notice: "Queued to be sent with your reason.", status: :see_other
    end

    private

    def back_with(**flash_options) = redirect_to(admin_unified_path, status: :see_other, **flash_options)
  end
end
