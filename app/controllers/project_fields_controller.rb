# One field of a project's details, read, changed and saved alone (version b of the project edit page, app/views/projects/edits/_b).
# Each row of that page is a Turbo Frame (field_<name>): Change loads the row's form into it (edit), Save answers with the row read again (update),
# Cancel loads the row read (show). Without JavaScript the same three are plain pages and Save goes back to the edit page.
# Every lookup goes through current_user.projects; :field is one of FIELDS (the route says so too).
class ProjectFieldsController < ApplicationController
  include ProjectDetailsParams

  FIELDS = %w[name hackatime repo_url demo_url about].freeze
  # The attributes each field may change: nothing else in the params is read, so a crafted request cannot change another field.
  ATTRIBUTES = { "name" => %i[name], "repo_url" => %i[repo_url], "demo_url" => %i[demo_url], "about" => %i[kind idea], "hackatime" => [] }.freeze

  before_action :require_login, :require_onboarded
  before_action :set_project, :set_field

  def show
    render_row
  end

  def edit
    load_picker(@project) if @field == "hackatime"
    render :edit
  end

  def update
    names = @field == "hackatime" ? ticked_hackatime_names : nil # only the Hackatime row carries a list; any other row never unlinks anything
    result = Projects::SaveDetails.call(project: @project, user: current_user, attributes: project_fields.slice(*ATTRIBUTES.fetch(@field)), hackatime_names: names, shown_names: (shown_hackatime_names if names))
    if result.ok?
      saved(result)
    else
      @chosen = chosen_hackatime_names if names
      load_picker(@project) if @field == "hackatime"
      render :edit, status: :unprocessable_content
    end
  end

  private

  # The row read again, with the "Saved" line, and the parts of the page that show the same facts (the name, the next step) drawn again. Without
  # Turbo (no JavaScript) the edit page itself, with the message every save gives.
  def saved(result)
    @project.reload
    @ships = current_user.ships.where(project_id: @project.id).newest_first.select(:id, :project_id, :status, :submitted_at, :reviewed_at, :created_at).to_a
    @open_ships = @project.ships.open_now.order(:id).to_a
    @window = Ships::Window.call(@project)
    respond_to do |format|
      format.turbo_stream { render :update }
      format.html { redirect_to edit_project_path(@project, params[:from] == "dashboard" ? { from: "dashboard" } : {}), notice: "Saved #{@project.display_name}.", status: :see_other }
    end
  end

  def render_row
    if turbo_frame_request?
      render :show
    else
      redirect_to edit_project_path(@project, params[:from] == "dashboard" ? { from: "dashboard" } : {}), status: :see_other
    end
  end

  def set_project
    @project = current_user.projects.find(params[:project_id])
  end

  def set_field
    @field = params[:field].to_s
    raise ActionController::RoutingError, "Not Found" unless FIELDS.include?(@field)
  end
end
