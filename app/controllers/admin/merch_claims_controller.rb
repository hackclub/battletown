module Admin
  # The staff queue of weekly merch-track claims (flag `merch_track`): requested first, filter by status, mark fulfilled,
  # cancel. Shows the person's display name, Slack id and verification status (staff need them to arrange delivery over
  # Slack); no address exists anywhere in this app. No coins are involved, so nothing is refunded. Below the queue is the one-off cleanup
  # of claims an old pod left without a week (MerchTrack::ResolveWeekless): it blocks release 2 until none is left.
  class MerchClaimsController < BaseController
    LIMIT = 200
    RESOLVED_NOTICES = {
      week_set: "The claim now has its week.",
      duplicate_removed: "The duplicate claim was removed; the other claim keeps the week.",
      unchanged: "That claim already has a week (or is gone), so nothing was changed."
    }.freeze

    before_action { require_feature!(:merch_track) }
    before_action :set_claim, only: %i[fulfill cancel]

    def index
      @status = MerchClaim::STATUSES.include?(params[:status]) ? params[:status] : nil
      scope = MerchClaim.includes(:user).queue_order
      scope = scope.where(status: @status) if @status
      @claims = scope.limit(LIMIT).to_a
      @requested_count = MerchClaim.where(status: "requested").count
      @weekless = MerchTrack::ResolveWeekless.pending
      @weekless_count = MerchTrack::ResolveWeekless.count
    end

    def fulfill
      audited("merch_claim_fulfilled") { MerchTrack::Fulfill.call(claim: @claim, by: current_user) }
      redirect_to back_path, notice: "Marked #{@claim.item_name} fulfilled."
    rescue MerchTrack::Error => error
      redirect_to back_path, alert: error.message
    end

    def cancel
      audited("merch_claim_cancelled") { MerchTrack::Cancel.call(claim: @claim, by: current_user) }
      redirect_to back_path, notice: "Cancelled #{@claim.item_name}."
    rescue MerchTrack::Error => error
      redirect_to back_path, alert: error.message
    end

    # Staff resolves one claim that has no week. A ticked box is the confirmation (the button also asks in a dialog), and nothing happens without it.
    def resolve_week
      return redirect_to(back_path, alert: "Tick the box to confirm before resolving. Nothing was changed.") if params[:confirm] != "1"

      result = ActiveRecord::Base.transaction do
        MerchTrack::ResolveWeekless.call(claim_id: params[:id], by: current_user).tap { |outcome| audit_resolution(outcome) }
      end
      redirect_to back_path, notice: RESOLVED_NOTICES.fetch(result.outcome)
    rescue MerchTrack::Error => error
      redirect_to back_path, alert: error.message
    end

    private

    # One action for both outcomes. The removed row is gone, so the kept claim is the subject; both ids and the count are in the metadata.
    def audit_resolution(result)
      return if result.outcome == :unchanged

      AdminAudit.record!(actor: current_user, action: "merch_claim_week_resolved", subject: [ "MerchClaim", result.kept_id ],
                         metadata: { claim_id: result.kept_id, removed_claim_id: result.removed_id, claims_removed: result.removed_id ? 1 : 0 })
    end

    def set_claim = @claim = MerchClaim.find(params[:id])

    # The change and its audit row in one transaction. The service is idempotent: a repeat that changes nothing writes nothing.
    def audited(action)
      ActiveRecord::Base.transaction do
        before = @claim.status
        yield
        AdminAudit.record!(actor: current_user, action: action, subject: @claim, metadata: { claim_id: @claim.id }) if @claim.reload.status != before
      end
    end

    # Keep the filter the staff member was looking at.
    def back_path = admin_merch_claims_path(status: (params[:status] if MerchClaim::STATUSES.include?(params[:status])))
  end
end
