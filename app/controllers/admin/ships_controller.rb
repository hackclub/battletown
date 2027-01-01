module Admin
  # The staff review queue, after Save Point's: the waiting ships, oldest first, with how long each has waited and who is reviewing it; "Review
  # next" (a POST) opens the oldest waiting ship nobody holds and claims it (Ships::Claim); after a decision the next one opens at once, until the
  # queue is empty. Skip passes a ship for this session. A ship that is not waiting any more (withdrawn, or decided by another admin) is reported,
  # never changed. Drafts are the teen's own and are never listed.
  #
  # The review page claims the ship by itself while the reviewer is really there (the tab is showing, the window has focus and they are not idle):
  # the page sends a heartbeat (`presence`) that takes or renews the claim and a `release` when they leave. A claim someone else holds is never
  # taken by a heartbeat; only "Take over" does that. A decision works for the
  # holder and on a ship nobody holds; on a ship another reviewer holds it is refused and the page comes back with what was typed, offering to take
  # over and decide in one step.
  class ShipsController < BaseController
    FILTERS = %w[submitted approved changes_needed rejected withdrawn].freeze
    ALL = "all".freeze
    LIMIT = 100
    # A waiting ship's age badge: muted under a day, a warning from a day, danger from three days.
    LATE = 1.day
    # How many waiting ships the strip of cards on a ship page shows.
    QUEUE_CARDS = 100
    VERY_LATE = 3.days

    before_action :set_ship, only: %i[show reviewer_ai reviewer_figures reviewer_lapse_split lapse_afk lift_cutoff approve reject request_changes reopen skip claim presence release draft snapshot activity readme fraud recheck_fraud]
    before_action :refuse_while_held, only: %i[approve reject request_changes lift_cutoff]

    def index
      # The queue is the waiting ships unless another status (or all) is asked for.
      @status = params[:status].to_s == ALL ? nil : (params[:status].to_s.presence_in(FILTERS) || "submitted")
      scope = visible.includes({ user: :slack_profile }, :project, :claimed_by)
      scope = scope.includes(:staff_images) if Features.enabled?(:ship_screenshots)
      scope = scope.where(status: @status) if @status
      # Only ships whose teen said they started from a tutorial (the tutorial guard); combines with the status.
      @tutorial = params[:tutorial].to_s == "1"
      scope = scope.where(tutorial_based: true) if @tutorial
      @ships = scope.review_order.limit(LIMIT).to_a
      # The status chips count what clicking them would show: with the tutorial filter on, only the tutorial ships (and the tutorial chip's own
      # count follows the status chosen), so no chip promises ships that are not there.
      @counts = (@tutorial ? visible.where(tutorial_based: true) : visible).group(:status).count
      @tutorial_count = visible.where(tutorial_based: true).then { |tutorials| @status ? tutorials.where(status: @status) : tutorials }.count
      # The whole queue, live, whatever the filters: how many wait, since when, and how many someone has open now.
      @waiting, @oldest_submitted_at, @being_reviewed = Ship.waiting.pick(
        Arel.sql("COUNT(*)"), Arel.sql("MIN(ships.submitted_at)"),
        Arel.sql(Ship.sanitize_sql_array([ "COUNT(*) FILTER (WHERE ships.claimed_by_id IS NOT NULL AND ships.claimed_at > ?)", Time.current - Ships::Claim::TTL ]))
      )
      @skipped = prune_skipped
    end

    def show
      Ships::AiCoding.fetch!(@ship)
      apply_cutoff
      load_context
    end

    # Review next: the oldest waiting ship this reviewer can take. `reset` forgets the ships skipped in this session first.
    def review_next
      session.delete(:skipped_ships) if params[:reset].present?
      open_next
    end

    # Not now: forget this ship for the session, let go of it, and open the next one.
    def skip
      session[:skipped_ships] = (skipped_ids - [ @ship.id ] + [ @ship.id ]).last(Ships::Claim::SKIP_LIMIT)
      Ships::Claim.release(@ship, reviewer: current_user)
      open_next
    end

    # The page's heartbeat: the reviewer is here, so take or renew the claim on a ship nobody else holds. Answers with who holds it, never changes a
    # ship that someone else has open.
    def presence
      return render(json: { held: false, own: true }) if @ship.user_id == current_user.id

      mine = Ships::Claim.acquire(@ship, current_user)
      holder = (holder_name(@ship) unless mine || !Ships::Claim.live?(@ship))
      render json: { held: mine, holder: holder, expires_at: (Ships::Claim.expires_at(@ship) if mine)&.iso8601 }
    end

    # The reviewer left (hidden tab, lost focus, idle): let go of their own claim so others can take the ship.
    def release
      Ships::Claim.release(@ship, reviewer: current_user)
      head :no_content
    end

    # Take over (claim a ship nobody holds, or renew your own claim), or with take_over=1 take it over from someone else. Never a decision.
    def claim
      take_over = params[:take_over].to_s == "1"
      if @ship.user_id == current_user.id
        redirect_to admin_ship_path(@ship), alert: Ships::Approve::OWN_SHIP_MESSAGE, status: :see_other
      elsif Ships::Claim.acquire(@ship, current_user, force: take_over)
        redirect_to admin_ship_path(@ship), notice: take_over ? "You have taken over this review." : "You are reviewing this ship. Others see it as yours for #{helpers.pluralize(Ships::Claim::TTL.in_minutes.to_i, 'minute')}.", status: :see_other
      elsif !Ship.waiting.exists?(id: @ship.id)
        redirect_to admin_ship_path(@ship), alert: "This ship is no longer waiting for review, so nothing was changed.", status: :see_other
      else
        redirect_to admin_ship_path(@ship), alert: "#{holder_name(@ship.reload)} has just started reviewing this ship.", status: :see_other
      end
    end

    # The slider's orange and green handles, saved as they are let go (JSON in, JSON out: the figures and what the limits make of them).
    def reviewer_figures
      return head(:forbidden) if @ship.user_id == current_user.id

      if Ships::AiCoding.set_reviewer_figures!(@ship, ai_hours: params[:ai_hours], art_hours: params[:art_hours], ai_reason: params[:ai_reason].is_a?(String) ? params[:ai_reason] : nil,
                                               lapse_hours: params.fetch(:lapse_hours, :keep), lapse_coding_hours: params.fetch(:lapse_coding_hours, :keep))
        AdminAudit.record!(actor: current_user, action: "ship_figures_set", subject: @ship,
                           metadata: { ship_id: @ship.id, reviewer_ai_hours: @ship.reviewer_ai_hours&.to_s, reviewer_art_hours: @ship.reviewer_art_hours&.to_s, reviewer_lapse_hours: @ship.reviewer_lapse_hours&.to_s, reviewer_lapse_coding_hours: @ship.reviewer_lapse_coding_hours&.to_s, reason: @ship.reviewer_ai_reason.to_s })
        limits = Ships::Limits.for(@ship)
        render json: { ai: limits.ai_coding / 3600.0, art: limits.art / 3600.0, most: limits.most / 3600.0, cut: limits.cut?, ai_cut: limits.ai_cut.positive?, art_cut: limits.art_cut.positive?,
                       reason: limits.reason, ai_raised: limits.ai_raised?, over_third: limits.over_third?, ai_reason: @ship.reviewer_ai_reason.to_s, most_text: Ships::Limits.format(limits.most), lapse: limits.lapse / 3600.0, lapse_cut: limits.lapse_cut / 3600.0, lapse_coding: limits.lapse_coding / 3600.0 }
      else
        render json: { error: @ship.errors.full_messages.first || "Not saved" }, status: :unprocessable_content
      end
    end

    # One Lapse recording's paint, saved while the reviewer watches it (JSON in, JSON out): the stretches painted art, code or ineligible and the stretches
    # watched, in real seconds (ShipLapseSplit). It rewrites the ship's Lapse totals from all the recordings and answers with them and whether this recording
    # is complete (watched to the end and fully painted), so the totals bar and the hours slider follow and the recording's required check can be done.
    def reviewer_lapse_split
      return head(:forbidden) if @ship.user_id == current_user.id
      return render(json: { error: "Not a recording id" }, status: :unprocessable_content) unless params[:timelapse_id].to_s.match?(/\A[\w-]{1,64}\z/)

      totals = ShipLapseSplit.save_review(@ship, timelapse_id: params[:timelapse_id], length: params[:length_seconds], segments: json_param(:segments), seen: json_param(:seen))
      return render(json: { error: "Only a ship in review takes this" }, status: :unprocessable_content) unless totals

      render json: lapse_split_answer(totals, @ship.lapse_splits.find_by!(timelapse_id: params[:timelapse_id].to_s))
    end

    # AFK detection (Lapse::Afk) for one recording the player has on Lapse. It reads the whole video with ffmpeg, so a job does it (LapseAfkJob) and keeps what it
    # found: the first ask starts it and answers `pending: true`, the page asks again until the answer is stored. `available: false` when ffmpeg is missing
    # on this server, the video cannot be read or the run timed out.
    def lapse_afk
      return head(:forbidden) if @ship.user_id == current_user.id
      return render(json: { error: "Not a recording id" }, status: :unprocessable_content) unless params[:timelapse_id].to_s.match?(/\A[\w-]{1,64}\z/)

      timelapse_id = params[:timelapse_id].to_s
      row = @ship.lapse_splits.find_by(timelapse_id: timelapse_id)
      return render(json: lapse_split_answer(ShipLapseSplit.totals(@ship.lapse_splits.reload, @ship.lapse_seconds.to_i), row).merge(available: true, afk: row.afk)) if row&.afk
      return render(json: { error: "Only a ship in review takes this" }, status: :unprocessable_content) unless @ship.status_submitted?
      return render(json: { available: false }) if params[:length_seconds].to_i <= 0 || LapseAfkJob.failed?(@ship, timelapse_id)

      LapseAfkJob.start(@ship, timelapse_id, params[:length_seconds])
      render json: { available: true, pending: true }
    end

    # Savepoint's reviewer AI override: the reviewer sets AI coding above Hackatime's figure, with what looked AI-generated.
    def reviewer_ai
      return head(:forbidden) if @ship.user_id == current_user.id

      if Ships::AiCoding.set_reviewer_ai!(@ship, params[:reviewer_ai_hours], params[:reviewer_ai_reason].is_a?(String) ? params[:reviewer_ai_reason] : nil)
        AdminAudit.record!(actor: current_user, action: "ship_ai_coding_set", subject: @ship,
                           metadata: { ship_id: @ship.id, hackatime_seconds: @ship.ai_coding_seconds.to_i, reviewer_ai_hours: @ship.reviewer_ai_hours&.to_s, reason: @ship.reviewer_ai_reason.to_s })
        redirect_to admin_ship_path(@ship), notice: (@ship.reviewer_ai_hours ? "AI coding set to #{@ship.reviewer_ai_hours.to_f} hrs." : "AI coding back to Hackatime's figure.")
      else
        # What was typed rides in the flash so the page comes back showing it, not the saved value.
        flash[:typed] = { "reviewer_ai_hours" => TypedFlash.bytes(text(:reviewer_ai_hours), 40), "reviewer_ai_reason" => TypedFlash.bytes(text(:reviewer_ai_reason), TYPED_MAX) }
        redirect_to admin_ship_path(@ship), alert: @ship.errors.full_messages.first || "AI coding was not changed."
      end
    end

    # Staff say another program's earlier claim was not the same work: the cutoff stops counting and every waiting ship it changed gets its hours back (a ship that
    # is no longer waiting keeps what it has, and its Undo is refused). A typed reason, audited with the ship, in one transaction with the change; the boss stage is told
    # only after that transaction has committed.
    def lift_cutoff
      return head(:forbidden) if @ship.user_id == current_user.id

      reason = params[:reason].is_a?(String) ? params[:reason] : ""
      record_id = params[:record_id].is_a?(String) ? params[:record_id].presence : nil
      lifted = ActiveRecord::Base.transaction do
        Ships::DoubleClaimFloor.lift!(@ship, actor: current_user, reason: reason, record_id: record_id).tap do |found|
          AdminAudit.record!(actor: current_user, action: "ship_double_claim_cutoff_lifted", subject: @ship, metadata: { ship_id: @ship.id, record_id: record_id.to_s.first(40), cutoffs: found.count, ships: found.moves.map { |move| move.ship.id }.join(","), reason: reason.squish.first(200) }) if found.count.positive?
        end
      end
      Ships::DoubleClaimFloor.announce(lifted)
      redirect_to admin_ship_path(@ship), notice: lift_notice(lifted)
    rescue ArgumentError => error
      flash[:typed] = { "cutoff_reason" => TypedFlash.bytes(reason, TYPED_MAX), "cutoff_record_id" => TypedFlash.bytes(record_id, 40) }
      redirect_to admin_ship_path(@ship), alert: error.message
    rescue Bosses::Chain::Busy
      flash[:typed] = { "cutoff_reason" => TypedFlash.bytes(reason, TYPED_MAX), "cutoff_record_id" => TypedFlash.bytes(record_id, 40) }
      redirect_to admin_ship_path(@ship), alert: "The boss chain is busy. Try again in a moment."
    end

    def approve
      seconds = Ships::Approve.seconds_from_hours(@ship, params[:approved_hours])
      Ships::ApprovalBlockers.check!(@ship, overrides_param)
      # One transaction with the audit row: the coins and the decision are never unrecorded.
      result = ActiveRecord::Base.transaction do
        Ships::Approve.call(ship: @ship, reviewer: current_user, approved_seconds: seconds, confirmed_quest_ids: confirmed_quest_ids, technical_features: params[:technical_features].is_a?(String) ? params[:technical_features] : nil,
                            overrides: overrides_param, reduction_reason: params[:approved_hours_reason].is_a?(String) ? params[:approved_hours_reason] : nil,
                            approval_message: params[:approval_message].is_a?(String) ? params[:approval_message] : nil,
                            next_time_todos: params[:next_time_todos].is_a?(String) ? params[:next_time_todos] : nil).tap do |done|
          next unless done.approved?

          AdminAudit.record!(actor: current_user, action: "ship_approved", subject: @ship,
                             metadata: { ship_id: @ship.id, approved_seconds: done.ship.approved_seconds, hours_reason: done.ship.approved_hours_reason.to_s, approval_note_chars: done.ship.approval_message.to_s.length, next_time_todos: done.ship.next_time_todos.size, base_coins: done.credit.base_coins, bonus_coins: done.credit.bonus_coins,
                                       quest_ids: done.quests.paid.map(&:quest_id).join(","), quest_coins: done.quests.coins })
          if done.ship.approval_overrides.any?
            AdminAudit.record!(actor: current_user, action: "ship_approval_overridden", subject: @ship,
                               metadata: Ships::ApprovalBlockers.audit_metadata(done.ship))
          end
          @ship.update_columns(review_record: Ships::ReviewCarry.record(@ship), review_draft: {}, review_draft_updated_at: nil, review_draft_updated_by_id: nil)
          Ships::Claim.release(@ship)
        end
      end
      if result.approved?
        open_next(notice: approved_notice(result))
      else
        redirect_to admin_ship_path(@ship), alert: "This ship is no longer waiting for review, so nothing was changed.", status: :see_other
      end
    rescue Ships::Approve::Invalid => error
      refuse_with_typed(error.message)
    end

    # REJECT: the project can't be shipped again and the hours stay spent (Ships::Reject).
    def reject
      reason = Ships::Reject.reason_from(preset: params[:reason_preset], note: params[:reason_note])
      result = decide("ship_rejected") { Ships::Reject.call(ship: @ship, reviewer: current_user, reason: reason) }
      if result.rejected?
        open_next(notice: "Ship rejected. This project can't be shipped again, and its hours stay spent.")
      else
        redirect_to admin_ship_path(@ship), alert: "This ship is no longer waiting for review, so nothing was changed.", status: :see_other
      end
    rescue Ships::Reject::Invalid => error
      refuse_with_typed(error.message)
    rescue Bosses::Chain::Busy
      refuse_with_typed("The boss chain is busy. Try again in a moment.")
    end

    # CHANGES NEEDED: the notes are a to-do list for the next ship, one thing per line, and the hours are free again (Ships::RequestChanges).
    def request_changes
      todos = Ships::RequestChanges.todos_from(preset: params[:reason_preset], note: params[:reason_note])
      result = decide("ship_changes_needed") { Ships::RequestChanges.call(ship: @ship, reviewer: current_user, todos: todos) }
      if result.changes_needed?
        open_next(notice: result.ship.boss_counted? ? "Changes asked for. Its boss had already been defeated: the teen can ship the same hours again and is paid as usual, and those hours deal no second hit." : "Changes asked for. The teen can do them and ship again.")
      else
        redirect_to admin_ship_path(@ship), alert: "This ship is no longer waiting for review, so nothing was changed.", status: :see_other
      end
    rescue Ships::Reject::Invalid => error
      refuse_with_typed(error.message)
    rescue Bosses::Chain::Busy
      refuse_with_typed("The boss chain is busy. Try again in a moment.")
    end

    # REOPEN: a ship that was sent back (changes needed or rejected) by mistake goes back to the queue as a waiting ship (Ships::Reopen). Never an approved one.
    def reopen
      previous = @ship.status
      reopened = ActiveRecord::Base.transaction do
        Ships::Reopen.call(ship: @ship, reviewer: current_user).tap do |done|
          AdminAudit.record!(actor: current_user, action: "ship_reopened", subject: @ship, metadata: { ship_id: @ship.id, previous_status: previous }) if done
        end
      end
      if reopened
        redirect_to admin_ship_path(@ship), notice: "Back in review. Approve it, reject it or ask for changes below.", status: :see_other
      else
        redirect_to admin_ship_path(@ship), alert: "Nothing was changed.", status: :see_other
      end
    rescue Ships::Reopen::Refused => error
      redirect_to admin_ship_path(@ship), alert: error.message, status: :see_other
    end

    # Autosave of the review page's unsent work (checklist answers, the outcome picked, the message, technical features). Last save wins, but a save
    # made over someone else's newer draft is refused (409) with who and when, so two reviewers don't silently overwrite each other. Never a decision.
    def draft
      return head(:forbidden) if @ship.user_id == current_user.id || !@ship.status_submitted?

      body = params.permit(:outcome, :note, :approval_message, :next_time_todos, :technical_features, answers: {}, overrides: {}, inputs: {}).to_h
      dismissed = Array(params[:dismissed]).grep(String).first(50)
      result = Ships::ReviewDraft.save(@ship, body, by: current_user, base: params[:base], force: params[:force].present?, dismissed: dismissed)
      return render(json: { conflict: true, by: result.by, at: result.at.iso8601 }, status: :conflict) if result.is_a?(Ships::ReviewDraft::Conflict)

      render json: { saved: true, at: result.at.iso8601 }
    rescue Ships::ReviewDraft::TooLarge
      head :payload_too_large
    end

    # The repository's visibility and commits inside the window, with coded time between commits when Hackatime can say (Ships::RepoActivity). Read by the
    # review page after it loads, so a slow GitHub never slows the page.
    def activity
      activity = Ships::RepoActivity.call(@ship)
      # The originality check is computed fresh each time (it reads other programs' rows, which are never cached or stored).
      # Only the recordings Lapse filed under one of the ship's Hackatime projects (never by title); `lapse_checked` is false when that could not be read.
      lapse = Lapse.timelapses(@ship.user, projects: @ship.hackatime_projects, from: Time.zone.at(activity[:from].to_f), to: Time.zone.at(activity[:to].to_f))
      render json: activity.merge(originality: Ships::Originality.call(@ship, info: activity[:info]), lapse: lapse.rows, lapse_checked: lapse.known,
                            lapse_splits: @ship.lapse_splits.to_h { |split| [ split.timelapse_id, { length: split.length_seconds, segments: split.segments, seen: split.seen, afk: split.afk, complete: split.complete?, saved_at: split.updated_at.to_i } ] })
    end

    # The repository's README as sanitized HTML, loaded by the review page when the README check is opened so GitHub never slows the page.
    def readme
      render json: Ships::Readme.call(@ship)
    end

    # Fraudy's check of each of the ship's Hackatime projects (Ships::FraudCheck), loaded by the review page and polled while it runs. A ship still waiting for review
    # starts any check that is missing; any other ship only shows what is already kept. `enabled` is false when the flag is off or there is no token.
    def fraud
      Ships::FraudCheck.request(@ship) if @ship.status_submitted?
      render json: fraud_payload
    end

    # "Check again": asks Fraudy afresh for every project. The audit row says how many projects, nothing else.
    def recheck_fraud
      if Ships::FraudCheck.enabled?
        Ships::FraudCheck.request(@ship, force: true)
        AdminAudit.record!(actor: current_user, action: "ship_fraud_rechecked", subject: @ship, metadata: { ship_id: @ship.id, projects: Ships::FraudCheck.projects_of(@ship).size })
      end
      render json: fraud_payload
    end

    # Fix up the current submission before it is reviewed: description and the two links only (nothing that moves hours, coins or the window). The
    # audit row names the fields that changed and how long each now is, never the words (they are the teen's).
    SNAPSHOT_FIELDS = %w[description repo_url demo_url].freeze

    def snapshot
      refusal = if !@ship.status_submitted? then "This ship is not waiting for review, so its snapshot can't change."
      elsif @ship.user_id == current_user.id then Ships::Approve::OWN_SHIP_MESSAGE
      elsif Ships::Claim.held_by_other?(@ship, current_user) then "#{holder_name(@ship)} is reviewing this ship right now, so nothing was changed."
      end
      if refusal
        return render(json: { error: refusal }, status: :unprocessable_content) if request.format.json?

        return redirect_to(admin_ship_path(@ship), alert: refusal, status: :see_other)
      end

      values = params.require(:ship).permit(*SNAPSHOT_FIELDS).to_h.transform_values { |value| value.to_s.strip.presence }
      # Corrections are the reviewers' own and internal: they are kept apart from the player's ship, which keeps what the player wrote.
      candidate = @ship.dup.tap { |copy| copy.assign_attributes(values) }
      invalid = values.keys.flat_map { |field| candidate.valid? ? [] : candidate.errors.full_messages_for(field) }
      saved = invalid.empty? && ActiveRecord::Base.transaction do
        edits = (@ship.snapshot_edits || {}).dup
        values.each { |field, value| value == @ship[field] ? edits.delete(field) : edits[field] = value }
        changed = SNAPSHOT_FIELDS.select { |field| values.key?(field) && edits[field] != @ship.snapshot_edits[field] }
        next true if changed.empty?

        @ship.update_columns(snapshot_edits: edits, updated_at: Time.current)
        AdminAudit.record!(actor: current_user, action: "ship_snapshot_edited", subject: @ship,
                           metadata: { ship_id: @ship.id, fields: changed.join(","), **changed.to_h { |field| [ "#{field}_length", values[field].to_s.length ] } })
        true
      end
      @ship.errors.add(:base, invalid.to_sentence) if invalid.any?
      if saved
        return render(json: { ok: true }) if request.format.json?

        redirect_to admin_ship_path(@ship), notice: "Snapshot saved.", status: :see_other
      else
        return render(json: { error: @ship.errors.full_messages.to_sentence }, status: :unprocessable_content) if request.format.json?

        flash.now[:alert] = @ship.errors.full_messages.to_sentence
        load_context
        render :show, status: :unprocessable_content
      end
    end

    private

    def fraud_payload
      return { enabled: false, checks: [], pending: false } unless Ships::FraudCheck.enabled?

      checks = Ships::FraudCheck.status(@ship)
      { enabled: true, checks: checks, pending: checks.any? { |check| check[:state] == "pending" } }
    end

    # The decision (the block calls the service) and its audit row in one transaction, then the review page's draft and the claim are cleared.
    def decide(audit_action)
      ActiveRecord::Base.transaction do
        yield.tap do |done|
          next unless done.decided?

          AdminAudit.record!(actor: current_user, action: audit_action, subject: @ship, metadata: { ship_id: @ship.id })
          @ship.update_columns(review_record: Ships::ReviewCarry.record(@ship), review_draft: {}, review_draft_updated_at: nil, review_draft_updated_by_id: nil)
          Ships::Claim.release(@ship)
        end
      end
    end

    def overrides_param = params[:overrides].respond_to?(:to_unsafe_h) ? params[:overrides].to_unsafe_h : {}

    def visible = Ship.where.not(status: "draft")

    def set_ship = @ship = visible.includes(:user, :project, :reviewer, :claimed_by).find(params[:id]).show_snapshot_edits!

    # Another reviewer holds this ship: nothing is decided, and the page comes back (422) with the hours, reason and note just typed, and forms
    # that take over and decide in one step (take_over=1). The holder, and anyone on a ship nobody holds, decides as usual (a decided ship has no
    # claim, so it still gets the usual "no longer waiting").
    def refuse_while_held
      return unless Ships::Claim.held_by_other?(@ship, current_user)
      return Ships::Claim.acquire(@ship, current_user, force: true) if params[:take_over].to_s == "1"

      @refused = true
      @form = { approved_hours: text(:approved_hours), approved_hours_reason: text(:approved_hours_reason), approval_message: text(:approval_message), next_time_todos: text(:next_time_todos), reason_preset: text(:reason_preset), reason_note: text(:reason_note) }
      flash.now[:alert] = "#{holder_name(@ship)} is reviewing this ship right now, so nothing was changed. What you typed is kept below: take over and decide, or leave it to them."
      load_context
      render :show, status: :unprocessable_content
    end

    # A decision the server refused (a bad hours figure, a missing reason, a busy chain): the ship page comes back (422) with the message and the
    # hours, reason and note just typed, instead of a blank form.
    def refuse_with_typed(message)
      @form = { approved_hours: text(:approved_hours), approved_hours_reason: text(:approved_hours_reason), approval_message: text(:approval_message), next_time_todos: text(:next_time_todos), reason_preset: text(:reason_preset), reason_note: text(:reason_note) }
      flash.now[:alert] = message
      load_context
      render :show, status: :unprocessable_content
    end

    # A JSON array sent as a string (the paint's segments); anything else is empty.
    def json_param(key)
      value = JSON.parse(params[key].to_s)
      value.is_a?(Array) ? value : []
    rescue JSON::ParserError
      []
    end

    def lapse_split_answer(totals, row) = { lapse_cut: totals[:cut] / 3600.0, lapse_coding: totals[:coding] / 3600.0, complete: row.complete?, segments: row.segments, seen: row.seen }

    # What is stashed in the flash rides in the 4 KB cookie session, so each value is cut: a long paste must never overflow it.
    TYPED_MAX = 300 # bytes (TypedFlash)

    def text(key) = params[key].is_a?(String) ? params[key] : ""

    # The quests the reviewer ticked (ids only; Quests::Bonus ignores any that are not attached to this ship).
    def confirmed_quest_ids = Array(params[:confirmed_quest_ids]).grep(String).first(20)

    # The ships skipped this session that are still waiting (the others are dropped from the session), for "Start again (N skipped)".
    def prune_skipped
      return 0 if skipped_ids.empty?

      session[:skipped_ships] = Ship.waiting.where(id: skipped_ids).pluck(:id)
      session[:skipped_ships].size
    end

    # The next ship for this reviewer, or the queue with a message saying why there is none.
    def open_next(notice: nil)
      ship = Ships::Claim.next_for(current_user, skip: skipped_ids)
      return redirect_to(admin_ship_path(ship), notice: notice, status: :see_other) if ship

      redirect_to admin_ships_path, notice: [ notice, empty_message ].compact.join(" "), status: :see_other
    end

    def empty_message
      counts = Ships::Claim.blocked_counts(current_user, skip: skipped_ids)
      return "The queue is empty: no ship is waiting for review." if counts[:waiting].zero?

      reasons = { held: "being reviewed by someone else", mine: "already open by you", skipped: "skipped by you", own: "your own" }
                .filter_map { |key, words| "#{counts[key]} #{words}" if counts[key].positive? }
      "Nothing left for you to review: #{helpers.pluralize(counts[:waiting], 'ship')} waiting (#{reasons.to_sentence})."
    end

    def skipped_ids = Array(session[:skipped_ships]).grep(Integer)

    # What Undo did, in words: how many ships got their hours back, and what happens to one that had been sent back.
    def lift_notice(lifted)
      return "There was no cutoff to undo." if lifted.count.zero?

      restored = lifted.moves.count { |move| move.status == :restored }
      note = +"Cutoff undone."
      note << " #{restored} #{'ship'.pluralize(restored)} counted all #{restored == 1 ? 'its' : 'their'} hours again." if restored.positive?
      note
    end

    def holder_name(ship) = ship.claimed_by&.display_name.presence || "Another reviewer"

    # Behind the flag `double_claim_floor`: a possible double claim found now moves the ship's hours before the page is read (the job after submit usually did
    # it already, and this is the fallback). Never fails the page.
    def apply_cutoff
      return unless HackatimeNameFloor.enabled? && @ship.status_submitted?

      @ship.reload if Ships::DoubleClaimFloor.call(@ship).changed?
    rescue StandardError => error
      Rails.logger.warn("double_claim_floor page check failed (#{error.class})")
    end

    def load_context
      @review = Ships::ReviewContext.new(@ship)
      @unsettled = Ships::Approve.unsettled_dates(@ship)
      @blockers = Ships::ApprovalBlockers.call(@ship)
      @cutoffs = Ships::DoubleClaimFloor.notes(@ship) # not behind the flag: a note and its Undo stay while the change rows exist
      @history = @review.history
      @links = @ship.project.hackatime_links.order(:id).pluck(:hackatime_project)
      @previous = visible.where(user_id: @ship.user_id).where.not(id: @ship.id).includes(:project).order(submitted_at: :desc, id: :desc).limit(10)
      @screenshot_compare = @review.screenshot_compare
      @streak = DailyResult.where(user_id: @ship.user_id).chronological.last
      @attached_quests = @review.attached_quests
      @already_counted = @review.already_counted
      @breakdown = @ship.coin_breakdown if @ship.status_approved?
      load_queue_place if @ship.status_submitted?
    end

    # Where this ship sits in the queue (oldest first) and its neighbours, for "3 of 12 waiting" and Previous / Next.
    def load_queue_place
      key = [ @ship.submitted_at, @ship.id ]
      @queue = Ship.waiting.includes({ user: :slack_profile }, :project, :claimed_by).then { |scope| Features.enabled?(:ship_screenshots) ? scope.includes(:images) : scope }.order(:submitted_at, :id).limit(QUEUE_CARDS).to_a
      @queue << @ship unless @queue.any? { |entry| entry.id == @ship.id }
      @queue_total = Ship.waiting.count
      at = @queue.index { |entry| entry.id == @ship.id }
      @queue_previous_id = @queue[at - 1].id if at.to_i.positive?
      @queue_next_id = @queue[at + 1]&.id if at
    end

    def quest_notice(quests)
      return "" if quests.paid.empty?

      " and #{helpers.pluralize(quests.coins, 'coin')} for #{helpers.pluralize(quests.paid.size, 'quest')}"
    end

    def approved_notice(result)
      credit = result.credit
      "Approved. Credited #{helpers.pluralize(credit.base_coins, 'coin')} plus #{helpers.pluralize(credit.bonus_coins, 'streak bonus coin')}#{quest_notice(result.quests)}."
    end
  end
end
