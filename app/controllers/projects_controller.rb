class ProjectsController < ApplicationController
  include ProjectDetailsParams

  before_action :require_sign_in_to_link, only: :link
  before_action :require_login, :require_onboarded
  # Every project lookup goes through current_user.projects: someone else's id is a plain 404.
  before_action :set_project, only: %i[edit destroy activate]
  before_action :set_project_to_link, only: %i[link save_link]

  # There is no projects page any more: the dashboard's project menu switches, adds and links, the edit page holds one project. An old bookmark or a
  # redirect that still names /projects lands on the dashboard, and a message set for it is kept (flash.keep) so it still shows there.
  def index
    flash.keep
    redirect_to dashboard_path
  end

  # A new project: a name, the Hackatime projects to count time from, or both. The page, and the same form inside the modal frame.
  def new
    @project = Project.new(user: current_user, kind: "undecided")
    load_picker
    @chosen = @options_ok && @options.one? ? @options : [] # a single candidate is pre-ticked: the tap on the button is the consent
  end

  def create
    name = project_fields[:name].to_s.squish
    names = chosen_hackatime_names.reject(&:blank?)
    return render_new_failure(Project.new(user: current_user, kind: "undecided", name: name.first(Project::NAME_RANGE.max)), "Give it a name or pick a Hackatime project.", names: names) if name.empty? && names.empty?

    made = Projects::Create.call(user: current_user, attributes: { name: name }, hackatime_names: names)
    if made.ok?
      project = made.project.reload
      track_event(:project_created, source: "new_project", project_kind: project.kind, nth: Analytics::Buckets.nth(current_user.projects.count))
      notice = project.active? ? "Added #{project.display_name}." : "Added #{project.display_name}. It becomes your active project when you start coding on it."
      redirect_to dashboard_path, notice: notice, status: :see_other
    else
      render_new_failure(made.project, nil, names: names)
    end
  end

  # The read-first rows: each field is saved alone by ProjectFieldsController, so there is no form here and no Hackatime list to load.
  def edit
    @suggestions = @project.link_suggestions.pending.order(:id)
    @window = Ships::Window.call(@project)
    @ships = ship_history([ @project ]).fetch(@project.id, [])
    @open_ships = @project.ships.open_now.order(:id).to_a
  end

  # The one "Link Hackatime projects" pop-up, on the dashboard: only the Hackatime projects, chosen from a searchable list of the ones they
  # have coded on. With a project id (or ?project=) it links to that project; without one linking makes the project, and the project takes its
  # name from the Hackatime project. The pop-up is this page's Turbo Frame; anything else (an address typed or followed, a link from the docs,
  # a message) goes to the dashboard, which opens the pop-up by itself (/dashboard?hackatime=1, DashboardController).
  def link
    return redirect_to(dashboard_path(hackatime: 1, project: @project.persisted? ? @project.id : nil)) unless turbo_frame_request?

    load_link_suggestions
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
      load_link_suggestions
      load_picker(@project)
      render :link, status: :unprocessable_content
    end
  end

  def destroy
    unless @project.deletable?
      return redirect_to(dashboard_path, alert: "#{@project.display_name} has a ship waiting or approved, so it can't be deleted.", status: :see_other)
    end

    @project.discard!
    redirect_to dashboard_path, notice: "#{@project.display_name} deleted.", status: :see_other
  end

  # Their own choice: it holds against the automatic switch (Projects::AutoSwitch).
  def activate
    @project.make_active!
    current_user.record_active_choice!
    redirect_to dashboard_path, notice: "#{@project.display_name} is now your active project.", status: :see_other
  end

  private

  # The new-project form again, with what was typed and ticked, and the error beside it.
  def render_new_failure(project, message, names: [])
    project.errors.add(:base, message) if message
    @project = project
    @chosen = names
    load_picker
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

  # The "is this yours?" questions that are waiting, shown at the top of the Hackatime pop-up.
  def load_link_suggestions
    @suggestions = current_user.link_suggestions.pending.includes(:project).order(:id)
  end

  def set_project
    @project = current_user.projects.find(params[:id])
  end

  # The link page: the project in the address (or chosen in the pop-up's select, ?project=), or (at /projects/link) a new one that linking will save.
  def set_project_to_link
    id = params[:id] || params[:project].presence
    @project = id ? current_user.projects.find(id) : Project.new(user: current_user, kind: "undecided")
  end

  # A signed-out visitor who followed a link to the pop-up (the docs, a message) goes through sign-in and comes back here, which then lands on the dashboard
  # with the pop-up open (the same way the feedback page does it: the Sign in button on the alert carries the path, see SignInReturn).
  def require_sign_in_to_link
    return if signed_in?

    flash[SignInReturn::FLASH] = link_projects_path
    redirect_to root_path, alert: "Sign up with Hack Club to continue."
  end
end
