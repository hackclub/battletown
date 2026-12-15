class ProjectsController < ApplicationController
  include ProjectDetailsParams

  before_action :require_login, :require_onboarded
  # Every project lookup goes through current_user.projects: someone else's id is a plain 404.
  before_action :set_project, only: %i[edit update destroy activate archive unarchive]
  before_action :set_project_to_link, only: %i[link save_link]

  def index
    Hackatime::SyncNow.later(current_user) # fresh hours for the next look, in the background (the ship form syncs on the spot)
    @overview = Projects::Overview.for(current_user)
    @live = current_user.projects.live.oldest_first.includes(:hackatime_links, :imported_ship)
    @archived = current_user.projects.archived.oldest_first.includes(:hackatime_links, :imported_ship)
    @suggestions = current_user.link_suggestions.pending.includes(:project).order(:id)
    load_picker
    @ships_by_project = ship_history(@live + @archived)
    @any_approved_ship = @ships_by_project.values.flatten.any?(&:status_approved?)
  end

  # A new project: a name, the Hackatime projects to count time from, or both. The page, and the same form inside the modal frame.
  def new
    @project = Project.new(user: current_user, kind: "undecided")
    @at_limit = at_project_limit?
    return if @at_limit

    load_picker
    @chosen = @options_ok && @options.one? ? @options : [] # a single candidate is pre-ticked: the tap on the button is the consent
  end

  def create
    return render_new_failure(Project.new(user: current_user, kind: "undecided"), "You can have up to #{Project::MAX_PER_USER} projects. Delete one you no longer need to add another.") if at_project_limit?

    name = project_fields[:name].to_s.squish
    names = chosen_hackatime_names.reject(&:blank?)
    return render_new_failure(Project.new(user: current_user, kind: "undecided", name: name.first(Project::NAME_RANGE.max)), "Give it a name or pick a Hackatime project.", names: names) if name.empty? && names.empty?

    made = Projects::Create.call(user: current_user, attributes: { name: name }, hackatime_names: names)
    if made.ok?
      project = made.project.reload
      track_event(:project_created, source: "new_project", project_kind: project.kind, nth: Analytics::Buckets.nth(current_user.projects.count))
      notice = project.active? ? "Added #{project.display_name}." : "Added #{project.display_name}. It becomes your active project when you start coding on it."
      redirect_to projects_path, notice: notice, status: :see_other
    else
      render_new_failure(made.project, nil, names: names)
    end
  end

  def edit
    load_edit
  end

  # The details and the Hackatime projects, saved together (Projects::SaveDetails). Ticking a project links it, unticking unlinks it.
  def update
    result = Projects::SaveDetails.call(project: @project, user: current_user, attributes: project_fields, hackatime_names: ticked_hackatime_names, add_names: typed_hackatime_names, shown_names: shown_hackatime_names)
    if result.ok?
      redirect_to (params[:from] == "dashboard" ? dashboard_path : projects_path), notice: "Saved #{@project.display_name}.", status: :see_other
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
    load_picker(@project)
    @chosen = @linked if @project.persisted? # Change from the dashboard: the project's current links start ticked
  end

  def save_link
    chosen = params.dig(:hackatime_link, :hackatime_projects)
    names = (chosen.is_a?(Array) ? chosen : Array(params.dig(:hackatime_link, :hackatime_project))).map { |name| name.to_s.strip }.reject(&:empty?) # the old typed field is still accepted from an old form
    result = if @project.persisted? && names.any?
      # The saved set equals what is ticked: ticking links, unticking unlinks (only the link, never time or ships).
      saved = Projects::SaveDetails.call(project: @project, user: current_user, hackatime_names: names)
      @link_change = saved
      Projects::LinkHackatime::Result.new(ok: saved.ok?, error: saved.project.errors.full_messages.to_sentence.presence, links: saved.added.map { |name| HackatimeLink.new(hackatime_project: name) })
    elsif @project.persisted?
      Projects::LinkHackatime.call(project: @project, user: current_user, project_name: nil, hackatime_names: names)
    else
      made = names.empty? ? nil : Projects::Create.call(user: current_user, attributes: {}, hackatime_names: names)
      if made.nil?
        Projects::LinkHackatime::Result.new(ok: false, error: "Pick a Hackatime project to link.", links: [])
      elsif made.ok?
        track_event(:project_created, source: "hackatime_link", project_kind: made.project.kind, nth: Analytics::Buckets.nth(current_user.projects.count))
        Projects::LinkHackatime::Result.new(ok: true, error: nil, links: made.project.hackatime_links.to_a)
      else
        Projects::LinkHackatime::Result.new(ok: false, error: made.project.errors.full_messages.to_sentence, links: [])
      end
    end
    if result.ok?
      redirect_to dashboard_path, notice: link_notice(result), status: :see_other
    else
      @error = result.error
      @chosen = names.map { |name| name.to_s.strip }
      load_picker(@project)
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

  # Their own choice: it holds against the automatic switch (Projects::AutoSwitch). `return_to` is "dashboard" or "projects" (the default).
  def activate
    if @project.make_active!
      current_user.record_active_choice!
      redirect_to (params[:return_to] == "dashboard" ? dashboard_path : projects_path), notice: "#{@project.display_name} is now your active project.", status: :see_other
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

  def at_project_limit? = current_user.projects.count >= Project::MAX_PER_USER

  # The new-project form again, with what was typed and ticked, and the error beside it.
  def render_new_failure(project, message, names: [])
    project.errors.add(:base, message) if message
    @project = project
    @at_limit = at_project_limit?
    @chosen = names
    load_picker unless @at_limit
    render :new, status: :unprocessable_content
  end

  # The toast after saving the Hackatime projects: what was linked and what was unlinked.
  def link_notice(result)
    removed = @link_change&.removed || []
    return "Linked #{result.links.map(&:hackatime_project).to_sentence}." if removed.empty? && result.links.any?

    parts = []
    parts << "Linked #{result.links.map(&:hackatime_project).to_sentence}" if result.links.any?
    parts << "Unlinked #{removed.to_sentence}" if removed.any?
    parts.any? ? "#{parts.join(". ")}." : "Your Hackatime projects are saved."
  end

  # Each project's ships, newest first, for the "Ships" part of its card: { project_id => [ship, ...] }. One query for all the
  # cards, and only the columns the card shows (so the description, the daily snapshot and the screenshots are not read).
  # The user is the current user's, so the card never reads `ship.user`.
  def ship_history(projects)
    ships = current_user.ships.where(project_id: projects.map(&:id)).newest_first
                        .select(:id, :project_id, :status, :coded_seconds, :approved_seconds, :rejection_reason, :review_todos, :reviewed_at, :boss_counted, :submitted_at, :created_at)
    ships.group_by(&:project_id)
  end

  def load_edit
    @suggestions = @project.link_suggestions.pending.order(:id)
    load_picker(@project)
    @window = Ships::Window.call(@project)
    @ships = ship_history([ @project ]).fetch(@project.id, [])
    @open_ships = @project.ships.open_now.order(:id).to_a
  end

  def set_project
    @project = current_user.projects.find(params[:id])
  end

  # The link page: the project in the address, or (at /projects/link) a new one that linking will save.
  def set_project_to_link
    @project = params[:id] ? current_user.projects.find(params[:id]) : Project.new(user: current_user, kind: "undecided")
  end
end
