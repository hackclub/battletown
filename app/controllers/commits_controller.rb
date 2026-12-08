# The commit pop-up's buttons on the dashboard. Each one goes back to the dashboard with the pop-up open (?commit=1), which then shows the new state.
class CommitsController < ApplicationController
  before_action :require_login
  before_action :require_onboarded

  # "Skip for now": skips the commit mark that is due today, whichever it is (the server decides, so a request can only ever skip what is due).
  def skip
    mark = dashboard.stage.commit_mark
    CommitSkip.find_or_create_by!(user_id: current_user.id, day: dashboard.today_date, mark: mark) if mark
    back
  end

  # "Check again": asks GitHub now, not the minute-old answer.
  def check
    dashboard.commit_check(fresh: true)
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
