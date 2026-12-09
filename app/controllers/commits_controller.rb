# The commit pop-up's buttons on the dashboard. Each one goes back to the dashboard with the pop-up open (?commit=1), which then shows the new state.
class CommitsController < ApplicationController
  before_action :require_login
  before_action :require_onboarded

  # "Skip for now": starts the active project's uncommitted-time clock over, as a commit would. Only while a commit is the next step (the server decides,
  # so a request can only ever skip what is due).
  def skip
    CommitSkip.create!(user_id: current_user.id, project_id: dashboard.project.id) if dashboard.stage.cta == :commit
    back
  end

  # "Check again": asks GitHub now, not the minute-old answer.
  def check
    dashboard.commit_check(fresh: true)
    back
  end

  # "Save" on the pick-your-repo step: sets the active project's GitHub link to the chosen repository. Only a repository from the player's own GitHub list
  # is taken (a made-up one is refused), and the project's own check has the last word.
  def repo
    project = current_user.active_project
    name = params[:repo].to_s
    if project.nil?
      flash[:alert] = "Pick a project first."
    elsif !Github::Repos.include?(user: current_user, name: name)
      flash[:alert] = "Pick one of the repositories in the list."
    elsif !project.update(repo_url: "https://github.com/#{name}")
      flash[:alert] = project.errors.full_messages.to_sentence
    end
    back
  end

  # Development only (with the fake GitHub): adds a commit made now.
  def fake
    return head :not_found unless Github::Config.dev_fake?

    Github::DevFake.add_commit!(current_user)
    back
  end

  private

  def dashboard = @dashboard ||= Dashboard::Presenter.new(user: current_user)

  def back = redirect_to(dashboard_path(commit: 1), status: :see_other)
end
