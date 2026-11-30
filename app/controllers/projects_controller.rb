class ProjectsController < ApplicationController
  include ProjectDetailsParams

  RETURN_TOS = %w[dashboard projects].freeze

  before_action :require_login, :require_onboarded
  # Every project lookup goes through current_user.projects: someone else's id is a plain 404.
  before_action :set_project, only: %i[edit update destroy activate archive unarchive link save_link]

  def index
    @live = current_user.projects.live.oldest_first.includes(:hackatime_links)
    @archived = current_user.projects.archived.oldest_first.includes(:hackatime_links)
    @suggestions = current_user.link_suggestions.pending.includes(:project).order(:id)
    @ships_by_project = ship_history(@live + @archived)
    @any_approved_ship = @ships_by_project.values.flatten.any?(&:status_approved?)
  end

  # The "Add a project" form: a name and the Hackatime projects. It is the content of the modal (a Turbo Frame request opened from the
  # dashboard and the projects page) and, with no JavaScript, a normal page.
  def new
    @project = current_user.projects.build(kind: "undecided")
    @return_to = return_to_param
    @form_token = SecureRandom.hex(8)
    load_picker
  end

  def create
    @return_to = return_to_param
    @form_token = params[:form_token].to_s.first(32).presence || SecureRandom.hex(8)
    # A second post of the same form (a double click, a retry) is answered like the first and creates nothing more.
    return redirect_after_create("That project was already added.") if session[:project_form_token].present? && session[:project_form_token] == @form_token

    # The name is the only must: no Hackatime project ticked still creates the project (the banner and the dashboard ask to link one).
    names = Array(hackatime_fields[:hackatime_projects]) + typed_hackatime_names
    result = Projects::Create.call(user: current_user, attributes: project_fields, hackatime_names: names)
    @project = result.project
    if result.ok?
      session[:project_form_token] = @form_token
      track_event(:project_created, source: @return_to == "dashboard" ? "dashboard_modal" : "projects_page", project_kind: @project.kind,
                                    nth: Analytics::Buckets.nth(current_user.projects.count))
      redirect_after_create(created_notice)
    else
      @chosen = names
      load_picker
      render :new, status: :unprocessable_content
    end
  end

  def edit
    load_edit
  end

  # The details and the Hackatime projects, saved together (Projects::SaveDetails). Ticking a project links it, unticking unlinks it.
  def update
    result = Projects::SaveDetails.call(project: @project, user: current_user, attributes: project_fields, hackatime_names: ticked_hackatime_names, add_names: typed_hackatime_names, shown_names: shown_hackatime_names)
    if result.ok?
      redirect_to projects_path, notice: "Saved #{@project.name}.", status: :see_other
    else
      @chosen = chosen_hackatime_names if ticked_hackatime_names
      load_edit
      render :edit, status: :unprocessable_content
    end
  end

  # The short way to link Hackatime, from the dashboard: only the name and the Hackatime projects, chosen from a searchable
  # list of the ones they have coded on. It also opens in the same modal as a new project.
  # A person with no Hackatime project to pick yet sees "Set up your editor" first (the editor guide, then Continue); Continue is this
  # same page with step=link, which is the form. Only this GET shows it: a refused save re-renders the form itself.
  def link
    load_picker
    @editor_step = @options.blank? && params[:step] != "link"
  end

  def save_link
    chosen = params.dig(:hackatime_link, :hackatime_projects)
    names = chosen.is_a?(Array) ? chosen : Array(params.dig(:hackatime_link, :hackatime_project)) # the typed field, when the list was not available
    result = Projects::LinkHackatime.call(project: @project, user: current_user, project_name: params.dig(:project, :name), hackatime_names: names)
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
      return redirect_to(projects_path, alert: "#{@project.name} has a ship waiting or approved, so it can't be deleted. Archive it instead.", status: :see_other)
    end

    @project.discard!
    redirect_to projects_path, notice: "#{@project.name} deleted.", status: :see_other
  end

  def activate
    if @project.make_active!
      redirect_to projects_path, notice: "#{@project.name} is now your active project.", status: :see_other
    else
      redirect_to projects_path, alert: "Unarchive #{@project.name} first to make it active.", status: :see_other
    end
  end

  def archive
    @project.archive!
    redirect_to projects_path, notice: "#{@project.name} archived. You can bring it back any time.", status: :see_other
  end

  def unarchive
    @project.unarchive!
    redirect_to projects_path, notice: "#{@project.name} is back.", status: :see_other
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
    notice = "#{@project.name} added."
    linked = @project.hackatime_links.any?
    notice += " Link a Hackatime project so your coding time counts." unless linked
    if @project.active?
      notice += " It is your active project."
      notice += " Add its GitHub link and a few words about it before you ship, or edit it any time." if linked && @return_to == "dashboard"
    elsif (current = current_user.active_project)
      notice += " #{current.name} is still your active project."
      flash[:activate_project] = @project.id
    end
    notice
  end

  def redirect_after_create(notice)
    redirect_to(@return_to == "dashboard" ? dashboard_path : projects_path, notice: notice, status: :see_other)
  end

  def set_project
    @project = current_user.projects.find(params[:id])
  end
end
