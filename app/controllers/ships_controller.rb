# A teen's own ships: the form (per project), one ship, withdraw. There is no list: the projects page shows each project's history. Signed in and onboarded only; every ship
# and project lookup goes through current_user, so someone else's id is a plain 404. Coding is never blocked here:
# when a project cannot be shipped yet the page says why and what to do next.
class ShipsController < ApplicationController
  include ProjectDetailsParams

  before_action :require_login, :require_onboarded
  before_action :set_project, only: %i[new create]
  before_action :set_ship, only: %i[show edit update withdraw]
  before_action :require_draft, only: %i[edit update]

  # The old ships list. Its address now leads to the projects page, where each project shows its own ships.
  def moved
    redirect_to projects_path
  end

  def show
    @breakdown = @ship.coin_breakdown if @ship.status_approved?
  end

  def new
    @carry_ship = carry_source
    open = @project.ships.open_now.order(:id).to_a
    draft = open.find(&:status_draft?)
    return redirect_to(edit_ship_path(draft), notice: "This project already has a draft ship.") if draft

    @ship = @project.ships.build(user: current_user, repo_url: @project.repo_url, demo_url: @project.demo_url)
    prefill_from_rejected
    load_window
    load_picker(@project)
    track_event(:ship_form_viewed)
  end

  # The ship form's kinds of post: the form saves itself as it is filled in (autosave=1: a draft, answered as JSON, see `autosave?`), "Submit ship" sends it
  # (Ships::Submit); "Save details" (the form shown while there is nothing to ship yet) writes only the project's details and Hackatime projects.
  def create
    return save_details_only if params[:ship_action].to_s == "details"

    submit_and_respond(nil)
  end

  def edit
    @project = @ship.project
    @project.repo_url = @ship.repo_url if @project.repo_url.blank? # an older draft's links are not lost
    @project.demo_url = @ship.demo_url if @project.demo_url.blank?
    carry_tutorial_answer(@ship)
    load_window
    load_picker(@project)
  end

  def update
    @project = @ship.project
    submit_and_respond(@ship)
  end

  def withdraw
    if Ships::Withdraw.call(ship: @ship)
      freed = " The hours you coded are free for your next ship." unless Ships::Deadline.closed_for?(@ship.project)
      redirect_to projects_path, notice: "Ship withdrawn.#{freed}", status: :see_other
    else
      redirect_to ship_path(@ship), alert: "This ship has already been decided, so it can't be withdrawn.", status: :see_other
    end
  rescue Ships::Withdraw::BossDefeated => error
    redirect_to ship_path(@ship), alert: error.message, status: :see_other
  rescue Bosses::Chain::Busy
    redirect_to ship_path(@ship), alert: "Busy right now. Try again in a moment.", status: :see_other
  end

  private

  def set_project = @project = current_user.projects.find(params[:project_id])

  def set_ship = @ship = current_user.ships.includes(:project).find(params[:id])

  def require_draft
    redirect_to ship_path(@ship), alert: "Only a draft can be edited." unless @ship.status_draft?
  end

  def open_ship_path(ship) = ship.status_draft? ? edit_ship_path(ship) : ship_path(ship)

  # Only the description and the "what I made my own" text are the ship's own; the links and the tutorial answer are the project's (see project_attributes).
  def ship_params
    raw = params[:ship]
    (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new).permit(:description, :made_it_own)
  end

  # What the player ticked that no check can know (the picture shows the project running, the README says how to run it, the playable link is up to
  # date). nil when the form sent none of the boxes (an older form, a script): the ship's saved ticks stay as they were.
  CONFIRMATIONS = { "shots" => "This screenshot shows my project running", "readme" => "My README says how to run it",
                    "playable" => "The playable link is updated with all of the changes I've made" }.freeze

  def confirmations_sent
    raw = params[:confirm]
    return unless raw.is_a?(ActionController::Parameters)

    CONFIRMATIONS.keys.to_h { |key| [ key, raw[key].to_s == "1" ] }
  end

  # The ship's own attributes for Ships::Submit: its text and the ticks.
  def ship_attributes
    attributes = ship_params.to_h.symbolize_keys
    ticks = confirmations_sent
    ticks ? attributes.merge(confirmations: ticks) : attributes
  end

  # The project fields the form sent. A form from before the two were merged (an open tab, a script) sent the links as ship[repo_url]
  # and ship[demo_url] with no project fields: they are taken as the project's.
  def project_attributes
    return project_fields if params[:project].is_a?(ActionController::Parameters)

    raw = params[:ship]
    return {} unless raw.is_a?(ActionController::Parameters)

    raw.permit(:repo_url, :demo_url).to_h.symbolize_keys
  end

  # The form's one button, "Submit N hours for review", sends ship_action=submit. The autosave sends ship_action=draft (and an older form's "Save draft" did too).
  def submitting? = params[:ship_action].to_s != "draft"

  # The form saving itself while it is filled in (ships/_form, ship_form_controller.js): the same save as "Save draft", answered as JSON instead of a page.
  def autosave? = params[:autosave].to_s == "1" && !submitting?

  def submit_and_respond(ship)
    submitting = submitting?
    @carry_ship = carry_source
    return render_shipping_closed(ship) if submitting && Ships::Deadline.closed_for?(@project)
    # The reviewer's notes from the project's last (changes needed) ship are for THIS ship: sending it needs each one ticked. A draft needs none.
    return render_reviewer_notes_error(ship) if submitting && reviewer_notes_unticked?(ship)
    plan = image_plan(ship)
    return render_image_errors(ship, plan) if plan&.errors?

    # Every ship needs a screenshot while the screenshot upload (flag `ship_screenshots`) is on, whether or not the Airtable push is.
    if submitting && plan && screenshot_required? && plan.count_after.zero?
      plan.errors << "Add at least one screenshot of your project before you submit it."
      @screenshot_error = plan.errors.last # shown beside the first slot too (ships/_image_fields), as well as in the box at the top
      return render_image_errors(ship, plan)
    end

    if submitting
      @confirmations_missing = confirmations_missing(plan)
      return render_confirmation_errors(ship) if @confirmations_missing.any?
    end

    # Flag `preship_warnings`: a repository with no project files, or time another program already counted, cannot be sent. Asked fresh, on the links this form is sending, before
    # anything is saved (and before the network of the R2 put). Whatever cannot be asked (GitHub, Hackatime, Airtable, Cupid down) never refuses.
    if submitting && (refused = preship_refusals).any?
      return render_preship_refusal(ship, refused)
    end

    # With the flag `r2_storage` on, the new pictures are put to R2 NOW, before the ship's transaction (which holds locks and must not wait on the
    # network). A failed put is a message in `errors` and nothing is saved; `finish!` below cleans up whichever way the save goes.
    plan&.stage!(actor: current_user)
    return render_image_errors(ship, plan) if plan&.errors?

    # nil (the form sent no notes at all) leaves saved notes alone; a form with the boxes always sends the hash.
    quest_notes = params[:quest_notes].respond_to?(:to_unsafe_h) ? params[:quest_notes].to_unsafe_h.transform_values(&:to_s) : nil
    missing = submitting ? quests_missing_notes(ship, quest_notes || {}) : []
    return render_quest_note_errors(ship, missing) if missing.any?

    # The screenshots and the quests the player ticked are saved in the ship's own transaction (Quests::Attach does nothing with the flag off).
    quest_ids = params[:quest_ids]
    quest_ids = Array(quest_ids).grep(String) unless quest_ids.nil?
    carried = carried_quest_ids # read before the save: a ship sent now answers the one that was sent back
    after_save = lambda do |saved_ship|
      plan.commit!(saved_ship) if plan&.changes?
      Quests::Attach.call(ship: saved_ship, quest_ids: quest_ids, notes: quest_notes, carried: carried, offered: offered_quest_ids) unless quest_ids.nil?
    end
    saved = Ships::Submit.call(project: @project, ship: ship, attributes: ship_attributes, submit: submitting, after_save: after_save,
                               project_attributes: project_attributes, hackatime_names: ticked_hackatime_names, add_names: typed_hackatime_names,
                               shown_names: shown_hackatime_names)
    if saved.persisted? && saved.errors.empty? && @project.errors.empty?
      return render_autosaved(saved) if autosave?

      # A sent ship goes back to the dashboard, which is already the keep-coding state; a draft save stays on the ship page.
      return redirect_to(dashboard_path, notice: (Ships::Deadline.passed? ? "Ship sent." : "Ship sent. Keep coding: your next hours go into your next ship."), status: :see_other) if submitting

      redirect_to ship_path(saved), notice: "Draft saved.", status: :see_other
    else
      @ship = saved
      @details_saved = @project.errors.empty? # the details went in even though the ship did not
      render_form(ship)
    end
  rescue Ships::Submit::AlreadyOpen => error
    return render(json: { open_path: open_ship_path(error.ship) }, status: :conflict) if autosave?

    redirect_to open_ship_path(error.ship), notice: "This project already has a ship in progress.", status: :see_other
  rescue Ships::Submit::Busy
    return render(json: { busy: true }, status: :service_unavailable) if autosave?

    # The boss chain lock was not free in time and Submit rolled EVERYTHING back, the project details too: say so and keep what the player typed.
    flash.now[:alert] = "Busy, please try again in a moment. Nothing was saved or sent, and what you typed is still in the form: press the button again."
    @ship = ship || @project.ships.build(user: current_user, **ship_params.to_h.symbolize_keys)
    @ship.assign_attributes(ship_params) # a draft being sent shows the stored text otherwise: the form must keep the unsaved edit (nothing is saved here)
    @details_saved = false
    render_form(ship)
  rescue Ships::Submit::Refused => error
    flash.now[:alert] = error.message if error.is_a?(Ships::Submit::SimulatedTime) # the form says what the other refusals mean by itself
    @ship = ship || @project.ships.build(user: current_user, **ship_params.to_h.symbolize_keys)
    @ship.assign_attributes(ship_params) # a draft's stored text would hide what the player just typed (nothing is saved here)
    @details_saved = true
    render_form(ship)
  ensure
    plan&.finish!
  end

  # The project's latest ship that needed changes (a draft or a withdrawn one is not a decision, and the ship being edited is this one), unless the player
  # has sent a ship since it was decided: that one answered it. The ship whose notes this form asks about. Nil when there is none to answer. With two
  # ships open at once, a waiting ship sent BEFORE the decision does not answer it.
  def reviewer_notes_sources(ship)
    scope = @project.ships.where.not(status: %w[draft withdrawn])
    scope = scope.where.not(id: ship.id) if ship&.persisted?
    scope.where(status: "changes_needed").order(:id).to_a.reject do |changes|
      changes.reviewed_at && scope.where("ships.submitted_at > ?", changes.reviewed_at).where.not(id: changes.id).exists?
    end
  end
  helper_method :reviewer_notes_sources

  # The value of a box on the form: its place in the list when one ship was sent back, "<ship id>-<place>" when several were (each has its own list).
  def reviewer_note_value(sources, source, index) = sources.size > 1 ? "#{source.id}-#{index}" : index.to_s
  helper_method :reviewer_note_value

  def reviewer_notes_ticked = Array(params[:notes_done]).grep(String).to_set
  helper_method :reviewer_notes_ticked

  def reviewer_notes_unticked?(ship)
    sources = reviewer_notes_sources(ship)
    sources.any? do |source|
      (0...Ships::ReviewerNotes.for(source).checks.size).any? { |index| !reviewer_notes_ticked.include?(reviewer_note_value(sources, source, index)) }
    end
  end

  # Shipping is over for this project: the page says so in place of the form (ships/_form), and nothing is saved.
  def render_shipping_closed(ship)
    @ship = ship || @project.ships.build(user: current_user)
    @details_saved = false
    render_form(ship)
  end

  # Nothing is saved: the form comes back with what was typed, the ticks kept, and the line beside the list.
  def render_reviewer_notes_error(ship)
    @ship = ship || @project.ships.build(user: current_user, **ship_params.to_h.symbolize_keys)
    @ship.assign_attributes(ship_params)
    @project.assign_attributes(project_attributes)
    @reviewer_notes_error = "Tick each thing the reviewer asked for once you have done it, then ship again."
    @ship.errors.add(:reviewer_notes, @reviewer_notes_error)
    @details_saved = false
    render_form(ship)
  end

  # Sending a ship needs a few words for each quest ticked (what the player did): the ids of the ticked quests with none. A draft may leave them open.
  def quests_missing_notes(ship, notes)
    return [] unless params[:quest_ids] && feature?(:quests, current_user)

    config = Quests::Config.current
    ticked = Array(params[:quest_ids]).grep(String).map { |id| Integer(id, exception: false) }.compact.uniq
    offered = Quests::Board.for(current_user).choices_for(ship, carried: carried_quest_ids).map { |item| item.quest.id }
    (ticked & offered).first(config.max_per_ship).select { |id| notes[id.to_s].to_s.strip.empty? }
  end

  # Nothing is saved: the form comes back with what was typed and the line beside each quest that still needs its answer.
  def render_quest_note_errors(ship, quest_ids)
    @ship = ship || @project.ships.build(user: current_user, **ship_params.to_h.symbolize_keys)
    @ship.assign_attributes(ship_params)
    @project.assign_attributes(project_attributes)
    @quest_note_errors = quest_ids
    @ship.errors.add(:quest_notes, "need an answer")
    @details_saved = false
    render_form(ship)
  end

  # The ticks a submit needs: the README and the playable link always, the picture when the ship will hold one. The labels are the form's own.
  # A submit that sent none of the boxes (an older open tab, a script) has ticked none: each one is missing, same as an unticked box.
  def confirmations_missing(plan)
    sent = confirmations_sent || {}

    needed = %w[readme playable]
    needed.unshift("shots") if plan && plan.count_after.positive?
    needed.reject { |key| sent[key] }
  end

  def render_confirmation_errors(ship)
    @ship = ship || @project.ships.build(user: current_user, **ship_params.to_h.symbolize_keys)
    @ship.assign_attributes(ship_params)
    @project.assign_attributes(project_attributes)
    @confirmations_missing.each { |key| @ship.errors.add(:base, "Tick \"#{CONFIRMATIONS.fetch(key)}\".") }
    @details_saved = false
    render_form(ship)
  end

  # The blocking pre-ship warnings that apply to what the form is sending now: its links, and the Hackatime projects ticked in it (the project's own when it sent none).
  def preship_refusals
    return [] unless Ships::Warnings::Live.enabled?(current_user)

    fields = project_attributes
    names = ticked_hackatime_names&.+(typed_hackatime_names)
    Ships::Warnings::Live.refusals(@project, repo_url: fields[:repo_url], demo_url: fields[:demo_url], names: names)
  end

  # Nothing is saved: the form comes back with what was typed and what is wrong, in words.
  def render_preship_refusal(ship, refused)
    @ship = ship || @project.ships.build(user: current_user, **ship_params.to_h.symbolize_keys)
    @ship.assign_attributes(ship_params)
    @project.assign_attributes(project_attributes)
    refused.each do |result|
      @ship.errors.add(:base, result.key == "double_dip" ? "#{helpers.preship_double_copy(result)} Link a different Hackatime project, then send it again." : helpers.preship_zip_copy(result).join(". "))
    end
    @details_saved = false
    render_form(ship)
  end

  # The autosave's answer: where the draft lives now (the first save makes it), and the pictures it holds, so the form can show what is saved
  # instead of the files it sent.
  def render_autosaved(saved)
    images = saved.images.reorder(:position).map { |image| { position: image.position, url: ship_image_path(saved, image.position), alt: image.alt_text(saved.project&.name) } }
    render json: { ok: true, ship_id: saved.id, update_path: ship_path(saved), edit_path: edit_ship_path(saved), images: images, same_shot: same_shot_as_last_ship?(saved),
                   csrf: form_authenticity_token(form_options: { action: ship_path(saved), method: :patch }) }
  end

  # True when one of this draft's saved screenshots is the same picture as one on the project's last ship. The check is the review page's own
  # (Ships::ReviewContext#screenshot_compare, same sha256 of the stored WebP), so the player is warned of exactly what the reviewer will see.
  # Only a saved ship can be checked: a picture chosen but not yet autosaved is not on the server yet.
  def same_shot_as_last_ship?(ship)
    return false unless ship&.persisted? && feature?(:ship_screenshots)

    Ships::ReviewContext.new(ship).screenshot_compare&.dig(:same) == true
  end
  helper_method :same_shot_as_last_ship?

  def render_form(ship)
    return render_autosave_errors if autosave?

    load_window
    @chosen = chosen_hackatime_names if ticked_hackatime_names
    load_picker(@project)
    render(ship ? :edit : :new, status: :unprocessable_content)
  end

  # What stopped the autosave, as words (the form shows them near the field, not as "could not save"): nothing was written.
  def render_autosave_errors
    messages = helpers.project_error_messages(@project) + helpers.ship_error_messages(@ship)
    render json: { ok: false, errors: messages.uniq }, status: :unprocessable_content
  end

  def save_details_only
    result = Projects::SaveDetails.call(project: @project, user: current_user, attributes: project_attributes,
                                        hackatime_names: ticked_hackatime_names, add_names: typed_hackatime_names,
                                        shown_names: shown_hackatime_names)
    return redirect_to(new_project_ship_path(@project, from: params[:from].presence), notice: "Details saved.", status: :see_other) if result.ok?

    @carry_ship = carry_source
    @ship = @project.ships.build(user: current_user)
    render_form(nil)
  end

  # Screenshots (flag `ship_screenshots`; with it off the upload fields are never read, so nothing is stored).
  # Every file is checked and re-encoded before the ship is saved: a bad one shows its message and saves nothing.
  def image_plan(ship)
    return unless feature?(:ship_screenshots)

    ShipImages::Plan.build(params: params[:images], ship: ship, carry_from: @carry_ship,
)
  end

  # A screenshot is needed to submit whenever the screenshot upload is on (flag `ship_screenshots`), even with the Airtable push (`unified_airtable`)
  # off. With the upload off there is no way to add one, and nothing is asked.
  def screenshot_required? = feature?(:ship_screenshots)
  helper_method :screenshot_required?

  # "Fix and ship again", or a new ship after a withdrawal: the ship (the teen's own, in this project) whose description and screenshots are
  # offered again (its quests come by every way onto the form, see carried_quest_ids). A changes-needed ship, or a ship that was sent and then withdrawn. With no `from`, the project's latest ship when it was withdrawn
  # after being sent (the player takes a ship back to change it and sends it again; nothing they wrote is lost).
  def carry_source
    return unless %w[new create].include?(action_name)

    sent_back = @project.ships.where(status: %w[changes_needed withdrawn]).where.not(boss_id: nil)
    return sent_back.find_by(id: params[:from]) if params[:from].present?
    return unless action_name == "new"

    latest = @project.ships.where.not(status: "draft").order(:id).last
    latest if latest&.status_withdrawn? && latest.boss_id
  end

  # The quests of the project's sent-back and withdrawn ships (Quests::Carry), plus any this form was already showing.
  def carried_quest_ids
    @carried_quest_ids ||= Quests::Carry.ids(@project, from: @carry_ship) | Quests::Carry.among(@project, offered_quest_ids)
  end
  helper_method :carried_quest_ids

  def offered_quest_ids = Array(params[:carried_quest_ids]).grep(String).filter_map { |id| Integer(id, exception: false) }
  helper_method :offered_quest_ids

  def render_image_errors(ship, plan)
    @ship = ship || @project.ships.build(user: current_user)
    @ship.assign_attributes(ship_params)
    @project.assign_attributes(project_attributes) # keep the typed GitHub link and tutorial answer (nothing is saved here)
    plan.errors.each { |message| @ship.errors.add(:base, message) }
    render_form(ship)
  end

  # What the form says: how much can be shipped and, if nothing can yet, why.
  def load_window
    Hackatime::SyncNow.now(current_user) # the ledger only holds what was synced; refresh it so time coded since the last sync is on this page
    @window = Ships::Window.call(@project)
    Ships::ShippedElsewhere.ensure_fresh(@project) # queues a background look when the last one is old; this page never waits on it
    @readiness = readiness
    @previous_ship = @project.ships.window_taken.where.not(id: @ship&.id).order(:window_end_date).last
  end

  def readiness
    return :rejected if @project.rejected_ship
    return :closed if Ships::Deadline.closed_for?(@project)
    return :no_link unless @project.hackatime_links.exists?
    return :no_hours if @window.empty?

    :ready
  end

  # "Fix and ship again": the description of the ship that needed changes (only the user's own). The links are the project's, which
  # may have been fixed since, so they are not taken from the old ship unless the project has none.
  def prefill_from_rejected
    rejected = @carry_ship
    return unless rejected

    @ship.assign_attributes(description: rejected.description, made_it_own: rejected.made_it_own)
    @project.repo_url = rejected.repo_url if @project.repo_url.blank?
    @project.demo_url = rejected.demo_url if @project.demo_url.blank?
    carry_tutorial_answer(rejected)
  end

  # The tutorial question is not asked twice: the project's own answer fills the form, and a ship's answer fills it when the project has none yet
  # (an older draft's, or the ship being fixed). Only the form's copy of the project: nothing is saved until the player sends it.
  def carry_tutorial_answer(ship)
    return unless @project.based_on_tutorial.nil? && !ship.tutorial_based.nil?

    @project.based_on_tutorial = ship.tutorial_based
    @project.tutorial_url = ship.tutorial_url
  end
end
