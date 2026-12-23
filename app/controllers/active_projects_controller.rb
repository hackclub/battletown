# Choosing the active project from a radio group on the projects page : PATCH /projects/active with project_id.
# It does what ProjectsController#activate does (their own choice, so it holds against the automatic switch) and answers the same way.
class ActiveProjectsController < ApplicationController
  before_action :require_login, :require_onboarded

  def update
    project = current_user.projects.find(params[:project_id]) # someone else's id, or none, is a plain 404
    project.make_active!
    current_user.record_active_choice!
    redirect_to projects_path, notice: "#{project.display_name} is now your active project.", status: :see_other
  end
end
