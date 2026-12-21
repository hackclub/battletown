# The commit pop-up's buttons on the dashboard. Each one goes back to the dashboard with the pop-up open (?commit=1), which then shows the new state.
class CommitsController < ApplicationController
  before_action :require_login
  before_action :require_onboarded
  background_endpoint :poll # the commit-watch controller's once-a-minute check; see BackgroundRequests

  # "I don't use GitHub" (step 1, or any state where GitHub gives no usable answer): the player stays in the manual mode (a git link, then "I've committed")
  # until they connect GitHub. A player who is connected but has no usable repository may choose it too, so nobody is stuck.
  def opt_out
    current_user.update_columns(github_opt_out_at: Time.current)
    back
  end

  # "I've committed" in the manual mode: the same as a commit found on GitHub, so the uncommitted-time clock starts over (the only way besides a found commit, now there is no skip). Only while a commit is the
  # next step, only for a player whose commits cannot be found (opted out, or a link to another git host) and only once the project has its git link.
  def committed
    if dashboard.stage.cta == :commit && dashboard.manual_commit? && current_user.active_project&.repo_url.present?
      CommitSkip.create!(user_id: current_user.id, project_id: dashboard.project.id, kind: "committed")
    end
    back
  end

  # "Save" on the git link step: sets the active project's git link to the pasted link (any https repository link, on any git host).
  def link
    project = current_user.active_project
    link = params[:repo_url].to_s.strip
    if project.nil?
      flash[:alert] = "Pick a project first."
    elsif link.blank?
      flash[:alert] = "Paste your project's git link first."
    elsif !project.update(repo_url: link)
      flash[:alert] = "That doesn't look like a link to a git repository. Paste the https link, like https://gitlab.com/you/your-repo."
    end
    back
  end

  # "Check again": asks GitHub now, not the minute-old answer.
  def check
    dashboard.commit_check(fresh: true)
    # The page that follows reads the last-commit lookup too (with tight timeouts): ask it now with the normal ones, so what it shows is this fresh answer.
    Dashboard::Presenter.new(user: current_user, fresh_commits: true).commit_progress
    back
  end

  # The dashboard's background check, once a minute while the tab shows and a commit is due on GitHub (commit-watch controller). It asks GitHub fresh, like "Check
  # again", but at most once per player per POLL_GAP however many tabs are open: a call inside the gap does nothing at all. The answer is JSON,
  # `committed` true once the commit step is no longer due (the page then swaps in the fresh step), `checked` false when nothing was asked.
  POLL_GAP = 55.seconds

  def poll
    return render(json: { checked: false, committed: false }) unless Rails.cache.write("github-commit-poll/#{current_user.id}", 1, unless_exist: true, expires_in: POLL_GAP)

    render json: { checked: true, committed: Dashboard::Presenter.new(user: current_user, fresh_commits: true).stage.cta != :commit }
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

  # "Save" under "Repo not in the list? Paste its link": for a public repository GitHub leaves out of the player's own list (one an organisation owns). Takes
  # a github.com link or owner/name, asks GitHub with the player's token whether it is public, and saves the repository's own name. At most one lookup per
  # PASTE_GAP per player, so the form cannot be used to spend GitHub's allowance.
  PASTE_GAP = 3.seconds
  PASTE_REFUSALS = {
    not_found: "GitHub can't show us that repository. It may be private, or the name may be misspelt. Only public repositories work.",
    busy: "GitHub is busy right now. Try again in a minute.",
    no_connection: "Connect GitHub again, then paste the link."
  }.freeze

  def repo_paste
    project = current_user.active_project
    url = pasted_repo_url(params[:repo_input])
    if project.nil?
      flash[:alert] = "Pick a project first."
    elsif url.nil?
      flash[:alert] = "Paste a link to a GitHub repository, like https://github.com/your-org/your-repo, or its name, like your-org/your-repo."
    elsif !Rails.cache.write("github-repo-paste/#{current_user.id}", 1, unless_exist: true, expires_in: PASTE_GAP)
      flash[:alert] = "Hold on a few seconds before trying again."
    else
      found = Github::Repos.public_repo(user: current_user, name: url.delete_prefix("https://github.com/"))
      if found.status != :ok
        flash[:alert] = PASTE_REFUSALS.fetch(found.status)
      elsif !project.update(repo_url: "https://github.com/#{found.name}")
        flash[:alert] = project.errors.full_messages.to_sentence
      end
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

  # "https://github.com/Octo/Cat", "github.com/octo/cat" or "octo/cat" -> "https://github.com/octo/cat"; nil for any other host, a deep link or anything else.
  def pasted_repo_url(input)
    text = input.to_s.strip
    text = "https://#{text}" if text.match?(%r{\A(?:www\.)?github\.com/}i)
    text = "https://github.com/#{text}" if text.match?(%r{\A[\w.-]+/[\w.-]+\z})
    url = Projects::RepoUrl.normalize(text)
    url if Projects::RepoUrl.github?(url)
  end

  def back = redirect_to(dashboard_path(commit: 1), status: :see_other)
end
