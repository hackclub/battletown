class ProjectsController < ApplicationController
  include ProjectDetailsParams

  RETURN_TOS = %w[dashboard projects].freeze

  before_action :require_login, :require_onboarded
  # Every project lookup goes through current_user.projects: someone else's id is a plain 404.
  before_action :set_project, only: %i[edit update destroy activate archive unarchive]
  before_action :set_project_to_link, only: %i[link save_link]

  def index
    @live = current_user.projects.live.oldest_first.includes(:hackatime_links)
    @archived = current_user.projects.archived.oldest_first.includes(:hackatime_links)
    @suggestions = current_user.link_suggestions.pending.includes(:project).order(:id)
    @ships_by_project = ship_history(@live + @archived)
    @any_approved_ship = @ships_by_project.values.flatten.any?(&:status_approved?)
  end

  def create
    @return_to = return_to_param
    # "Add a project" is one button with no form: it makes a project with no name and no Hackatime link (the name comes from the first
    # Hackatime project linked, or from the edit page). A double click is answered like the first when the page sent a token.
    @form_token = params[:form_token].to_s.first(32).presence
    return redirect_after_create("That project was already added.") if @form_token && session[:project_form_token] == @form_token

    result = Projects::Create.call(user: current_user, attributes: project_fields, hackatime_names: [])
    @project = result.project
    if result.ok?
      session[:project_form_token] = @form_token if @form_token
      track_event(:project_created, source: @return_to == "dashboard" ? "dashboard_modal" : "projects_page", project_kind: @project.kind,
                                    nth: Analytics::Buckets.nth(current_user.projects.count))
      redirect_after_create(created_notice)
    else
      redirect_after_create(@project.errors.full_messages.to_sentence.presence || "Couldn't add that project.", flash_type: :alert)
    end
  end

  def edit
    load_edit
  end

  # The details and the Hackatime projects, saved together (Projects::SaveDetails). Ticking a project links it, unticking unlinks it.
  def update
    result = Projects::SaveDetails.call(project: @project, user: current_user, attributes: project_fields, hackatime_names: ticked_hackatime_names, add_names: typed_hackatime_names, shown_names: shown_hackatime_names)
    if result.ok?
      redirect_to projects_path, notice: "Saved #{@project.display_name}.", status: :see_other
    else
      @chosen = chosen_hackatime_names if ticked_hackatime_names
      load_edit
      render :edit, status: :unprocessable_content
    end
  end

  # The short way to link Hackatime, from the dashboard: only the Hackatime projects, chosen from a searchable list of the ones they
  # have coded on. It opens in a modal. With a project id it links to that project; without one (/projects/link) linking makes the
  # project, and the project takes its name from the Hackatime project.
  def link
    @project.name = project_fields[:name].to_s.first(Project::NAME_RANGE.max) if project_fields[:name].present? # the name typed before "Try again"
    load_picker
  end

  def save_link
    chosen = params.dig(:hackatime_link, :hackatime_projects)
    names = (chosen.is_a?(Array) ? chosen : Array(params.dig(:hackatime_link, :hackatime_project))).map { |name| name.to_s.strip }.reject(&:empty?) # the old typed field is still accepted from an old form
    result = if @project.persisted?
      Projects::LinkHackatime.call(project: @project, user: current_user, project_name: nil, hackatime_names: names)
    else
      made = names.empty? ? nil : Projects::Create.call(user: current_user, attributes: {}, hackatime_names: names)
      if made.nil?
        Projects::LinkHackatime::Result.new(ok: false, error: "Pick a Hackatime project to link.", links: [])
      elsif made.ok?
        Projects::LinkHackatime::Result.new(ok: true, error: nil, links: made.project.hackatime_links.to_a)
      else
        Projects::LinkHackatime::Result.new(ok: false, error: made.project.errors.full_messages.to_sentence, links: [])
      end
    end
    if result.ok?
      redirect_to dashboard_path, notice: "Linked #{result.links.map(&:hackatime_project).to_sentence}.", status: :see_other
    else
      @error = result.error
      @chosen = names.map { |name| name.to_s.strip }
      load_picker
      render :link, status: :unprocessable_content
    end
  end

  def destroy
    unless @project.deletable?
      return redirect_to(projects_path, alert: "#{@project.display_name} has a ship waiting or approved, so it can't be deleted. Archive it instead.", status: :see_other)
    end

    @project.discard!
    redirect_to projects_path, notice: "#{@project.display_name} deleted.", status: :see_other
  end

  def activate
    if @project.make_active!
      redirect_to projects_path, notice: "#{@project.display_name} is now your active project.", status: :see_other
    else
      redirect_to projects_path, alert: "Unarchive #{@project.display_name} first to make it active.", status: :see_other
    end
  end

  def archive
    @project.archive!
    redirect_to projects_path, notice: "#{@project.display_name} archived. You can bring it back any time.", status: :see_other
  end

  def unarchive
    @project.unarchive!
    redirect_to projects_path, notice: "#{@project.display_name} is back.", status: :see_other
  end

  private

  # Each project's ships, newest first, for the "Ships" part of its card: { project_id => [ship, ...] }. One query for all the
  # cards, and only the columns the card shows (so the description, the daily snapshot and the screenshots are not read).
  # The user is the current user's, so the card never reads `ship.user`.
  def ship_history(projects)
    ships = current_user.ships.where(project_id: projects.map(&:id)).newest_first
                        .select(:id, :project_id, :status, :coded_seconds, :approved_seconds, :rejection_reason, :submitted_at, :created_at)
    ships.group_by(&:project_id)
  end

  def load_edit
    @suggestions = @project.link_suggestions.pending.order(:id)
    load_picker(@project)
    @window = Ships::Window.call(@project)
    @open_ship = @project.ships.open_now.first
  end

  # Where a new project lands: the dashboard when it was added from there, otherwise the projects page. Anything else is ignored.
  def return_to_param = params[:return_to].to_s.in?(RETURN_TOS) ? params[:return_to].to_s : nil

  # What the page says after a project was added: one short banner. A project with no Hackatime project yet says to link one (the
  # dashboard keeps its own "Link a Hackatime project" button). A new project is the active one only when none was (see
  # Project#claim_active_slot); when another one already is, the banner says so and carries a "Make it active" button (the layout draws
  # it from flash[:activate_project]).
  def created_notice
    notice = @project.name.present? ? "#{@project.name} added." : "Your project was added."
    linked = @project.hackatime_links.any?
    notice += " Link a Hackatime project so your coding time counts." unless linked
    if @project.active?
      notice += " It is your active project."
      notice += " Add its GitHub link and a few words about it before you ship, or edit it any time." if linked && @return_to == "dashboard"
    elsif (current = current_user.active_project)
      notice += " #{current.display_name} is still your active project."
      flash[:activate_project] = @project.id
    end
    notice
  end

  def redirect_after_create(message, flash_type: :notice)
    redirect_to(@return_to == "dashboard" ? dashboard_path : projects_path, flash_type => message, status: :see_other)
  end

  def set_project
    @project = current_user.projects.find(params[:id])
  end

  # The link page: the project in the address, or (at /projects/link) a new one that linking will save.
  def set_project_to_link
    @project = params[:id] ? current_user.projects.find(params[:id]) : Project.new(user: current_user, kind: "undecided")
  end
end
