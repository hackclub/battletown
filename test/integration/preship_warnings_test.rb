require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/preship_warnings_support"
require_relative "../support/hackatime_helper"

# The pre-ship warnings on the ship form and the dashboard, behind the flag `preship_warnings`: each shows with the flag on and is hidden with it off, an answer that could not be
# asked shows nothing, and the two that BLOCK (no project files, a double claim) are refused by the server, not only drawn.
class PreshipWarningsTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include PreshipWarningsSupport
  include HackatimeHelper

  Live = Ships::Warnings::Live
  NOW = Time.utc(2026, 12, 10, 12)

  setup do
    travel_to NOW
    OmniAuth.config.test_mode = true
    use_memory_cache
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30)
    @project = make_project(@user)
    @project.update_columns(repo_url: REPO_URL)
    (1..3).each { |back| code(@user, @today - back, 3600) }
    Live.http = fake_github
    Live.double_claim = -> { UnifiedYsws::DoubleClaim::Verdict.new(status: :checked, claims: [], recent: 0, reason: nil) }
    Live.cupid = -> { nil }
  end

  teardown do
    reset_preship
    stop_fake_hackatime
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def form
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_response :success
  end

  def ship_params(repo_url: REPO_URL, demo_url: "https://play.example.com/farm")
    { ship: { description: "Built the cow physics." }, project: { repo_url: repo_url, demo_url: demo_url, based_on_tutorial: "false" }, ship_action: "submit", confirm: { readme: "1", playable: "1" } }
  end

  # --- README, option: a note under the README tick box ---

  test "a thin README gets a note under its tick box with an Edit it on GitHub link, with the flag on" do
    Live.http = fake_github(readme: "A game.")
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-readme]", 1
    assert_select "[data-testid=preship-readme]", text: /Your README is only a few lines\. Say what your project is and how to run or play it\./
    assert_select "[data-testid=preship-readme] a[href=?][target=_blank]", "https://github.com/octo/space-farm/edit/main/README.markdown", text: "Edit it on GitHub"
    assert_select "label.option:has(#confirm-readme) + [data-testid=preship-readme]", 1, "the note sits right under the tick box"
  end

  test "the README link is left out when GitHub did not give the README's address" do
    github = fake_github(readme: "A game.")
    Live.http = ->(path) { code, body = github.call(path); [ code, (path.include?("/readme") ? JSON.parse(body).except("html_url").to_json : body) ] }
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-readme]", 1
    assert_select "[data-testid=preship-readme] a", 0
  end

  test "a README that says enough, or one that could not be read, gets no note; and with the flag off nothing is asked or drawn" do
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-readme]", 0
    Rails.cache.clear
    Live.http = fake_github(readme: "A game.")
    form
    assert_select "[data-testid=preship-readme]", 0, "flag off"
    Rails.cache.clear
    Live.http = down_github
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-readme]", 0, "unchecked is never a warning"
  end

  # --- playable link: a note under the play link, with how to make a release ---

  test "a playable link that is only a GitHub code page gets a note with the how to make a release steps that open in place" do
    @project.update_columns(demo_url: "https://github.com/octo/space-farm")
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-playable]", 1
    assert_select "[data-testid=preship-playable] p", text: /Your playable link is a GitHub page with only code\. Put what people need to run it/
    assert_select "[data-testid=preship-playable] details summary", text: "How to make a release"
    assert_select "[data-testid=preship-playable] details ol li", 4
    assert_select "[data-testid=preship-playable] details ol li:first-child", text: "Build your project the way people will run it, like an .exe or an app."
    assert_select "[data-testid=preship-playable]", text: /zip of the build/, count: 0
    assert_select "[data-testid=preship-playable] details[open]", 0
    assert_select ".field:has(input[data-ship-form-target=demo]) + [data-testid=preship-playable]", 1, "the note sits right under the link"
  end

  test "a playable link on any other host gets no note, the flag off hides it, and an unreadable release is unchecked" do
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-playable]", 0
    @project.update_columns(demo_url: "https://github.com/octo/space-farm")
    Rails.cache.clear
    form
    assert_select "[data-testid=preship-playable]", 0, "flag off"
    @project.update_columns(demo_url: "https://github.com/octo/space-farm/releases/tag/v1")
    Rails.cache.clear
    Live.http = down_github
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-playable]", 0
  end

  # --- a repository with only a zip: a red alert, Submit locked, refused by the server ---

  test "a repository holding only a zip gets a red alert at the top, and both Submit buttons are locked" do
    Live.http = fake_github(files: %w[space-farm.zip README.md])
    with_feature(:preship_warnings) { form }
    assert_select ".ship-sheet > [data-testid=preship-zip].alert[data-variant=destructive][role=alert]", text: /Your repo has only a zip\. Unzip it and commit the files inside, your code and everything it needs to run/
    assert_select "[data-testid=preship-zip]", text: /godot/i, count: 0
    assert_select "button.ship-submit[data-preship-locked=1]", 2
    assert_select ".preship-lock", text: /Locked until the repo has the files/
    assert_select "form#ship-form", 1, "the form is still there"
  end

  test "no alert and no lock with the flag off, with real files in the repository, or when GitHub would not say" do
    Live.http = fake_github(files: %w[space-farm.zip])
    form
    assert_select "[data-testid=preship-zip], [data-preship-locked], .preship-lock", 0
    Rails.cache.clear
    Live.http = fake_github(files: %w[main.py])
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-zip], [data-preship-locked]", 0
    Rails.cache.clear
    Live.http = down_github
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-zip], [data-preship-locked]", 0
  end

  test "the server refuses a ship whose repository holds only a zip, even when the form is posted by hand" do
    Live.http = fake_github(files: %w[space-farm.zip])
    sign_in_as @user
    with_feature(:preship_warnings) do
      assert_no_difference "Ship.count" do
        post project_ships_path(@project), params: ship_params
      end
    end
    assert_response :unprocessable_content
    assert_select ".alert, [role=alert]", text: /Your repo has only a zip/
  end

  test "the server refuses a zip-only repository typed into the form now, not only the saved one" do
    Live.http = ->(path) { path.include?("/repos/octo/zipped") ? fake_github(files: %w[a.zip]).call(path) : fake_github.call(path) }
    sign_in_as @user
    with_feature(:preship_warnings) do
      assert_no_difference("Ship.count") { post project_ships_path(@project), params: ship_params(repo_url: "https://github.com/octo/zipped") }
      assert_response :unprocessable_content
      assert_difference("Ship.count", 1) { post project_ships_path(@project), params: ship_params }
    end
  end

  test "the server lets the ship through with the flag off, with real files, and when GitHub could not be asked" do
    sign_in_as @user
    Live.http = fake_github(files: %w[space-farm.zip])
    assert_difference("Ship.count", 1) { post project_ships_path(@project), params: ship_params }
    @project.ships.update_all(status: "withdrawn")
    with_feature(:preship_warnings) do
      Live.http = down_github
      assert_difference("Ship.count", 1) { post project_ships_path(@project), params: ship_params }
    end
  end

  test "a draft is never refused: the autosave works while the repository is wrong" do
    Live.http = fake_github(files: %w[space-farm.zip])
    sign_in_as @user
    with_feature(:preship_warnings) do
      assert_difference("Ship.count", 1) { post project_ships_path(@project), params: ship_params.merge(ship_action: "draft", autosave: "1") }
    end
    assert_response :success
  end

  # --- double dipping: a card replaces the form ---

  test "time another program already counted replaces the form with one card and a way to link a different project" do
    Live.double_claim = -> { verdict(programs: [ "Cupid" ]) }
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-double]", 1
    assert_select "[data-testid=preship-double]", text: /Before you ship\s+This project's Hackatime time is already counted in Cupid\. Hours only count for one program/
    assert_select "[data-testid=preship-double] a[href=?]", dashboard_path, text: "Back to the dashboard"
    assert_select "[data-testid=preship-double] a[href=?]", edit_project_path(@project, from: "dashboard"), text: "Link a different Hackatime project"
    assert_select "form#ship-form", 0
    assert_select "p.ship-bar-line .ship-line", text: /#{Regexp.escape(@project.name)} · ship 1 · .* · Not sent yet/, count: 1
    assert_select "[data-testid=preship-double] .btn[data-variant=cream]", 0
    assert_select "[data-testid=preship-double]", text: /Double Dip/, count: 0
  end

  test "no card with the flag off, for a record that could not hold this time, or when the check could not run" do
    Live.double_claim = -> { verdict }
    form
    assert_select "[data-testid=preship-double]", 0
    assert_select "form#ship-form", 1
    Rails.cache.clear
    Live.double_claim = -> { verdict(possible: false) }
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-double]", 0
    Rails.cache.clear
    Live.double_claim = -> { UnifiedYsws::DoubleClaim::Verdict.unchecked("no_token") }
    Live.cupid = -> { raise "Cupid is down" }
    with_feature(:preship_warnings) { form }
    assert_select "[data-testid=preship-double]", 0
    assert_select "form#ship-form", 1
  end

  test "the server refuses a double claim, and lets the ship through when the claim could not be checked" do
    Live.double_claim = -> { verdict }
    sign_in_as @user
    with_feature(:preship_warnings) do
      assert_no_difference("Ship.count") { post project_ships_path(@project), params: ship_params }
      assert_response :unprocessable_content
      assert_select "[data-testid=preship-double]", 1
      assert_select "[data-testid=preship-double]", text: /already counted in Cupid/
      Live.double_claim = -> { UnifiedYsws::DoubleClaim::Verdict.unchecked("airtable_error") }
      assert_difference("Ship.count", 1) { post project_ships_path(@project), params: ship_params }
    end
  end

  test "a Cupid page that is no longer listed warns but never blocks the ship" do
    Live.cupid = -> { { "game" => { "listed" => false, "ships" => 1, "approvedHours" => 2.0 } } }
    sign_in_as @user
    with_feature(:preship_warnings) do
      assert_difference("Ship.count", 1) { post project_ships_path(@project), params: ship_params }
    end
  end

  # --- the dashboard: the commit step and the AI badge ---

  def dashboard
    connect_hackatime(@user) unless @user.hackatime_connection
    Flipper.enable(:dashboard_v2)
    sign_in_as @user
    result = Github::Result.new(status: :ok, commits: [], repo: nil)
    stub_method(Github::Commits, :since, ->(**) { result }) do
      stub_method(Github::Commits, :today, ->(**) { result }) do
        get dashboard_path
      end
    end
    assert_response :success
  end

  def remember(key, status, facts)
    Live.write(@project, key, Live.inputs_for(@project), Ships::Warnings::Result.new(key: key, status: status, facts: facts))
  end

  test "too few commits turn the band's one spot into a Commit and push step with the words under it" do
    remember("commit_cadence", :warn, { reason: "no_commits", hours: 3.0, commits: 0 })
    with_feature(:preship_warnings) { dashboard }
    assert_select ".stage__next .next-step a.next-step__row[href=?][target=_blank]", docs_section_path("github", anchor: "commit"), text: /Commit and push/
    assert_select ".stage__next .next-step__note", text: "You've coded 3 hours and made no commit yet. Commit and push as you work, about once an hour."
  end

  test "the commit step is not drawn with the flag off, with nothing warned, or when the answer is not remembered yet (and then nobody is asked on the render)" do
    remember("commit_cadence", :warn, { reason: "no_commits", hours: 3.0, commits: 0 })
    dashboard
    assert_select ".next-step__row", text: /Commit and push/, count: 0
    Rails.cache.clear
    calls = []
    Live.http = fake_github(calls: calls)
    assert_enqueued_jobs(1, only: Ships::WarmWarningsJob) { with_feature(:preship_warnings) { get dashboard_path } }
    assert_select ".next-step__row", text: /Commit and push/, count: 0
    assert_empty calls, "a dashboard render never asks GitHub"
    remember("commit_cadence", :ok, { hours: 3.0, commits: 4 })
    with_feature(:preship_warnings) { get dashboard_path }
    assert_select ".next-step__row", text: /Commit and push/, count: 0
  end

  test "an AI badge shows from about a quarter of the hours and opens a card with the words" do
    remember("ai_share", :ok, { hackatime_share: 0.27, ai_hours: 0.81, commits: 3 })
    with_feature(:preship_warnings) { dashboard }
    assert_select ".stage__next details.preship-flag[open] summary.badge[data-variant=warning]", text: "AI warning"
    assert_select "summary.preship-flag__badge", text: /%/, count: 0
    assert_select "summary.preship-flag__badge svg.icon--info", 1
    assert_select "summary.preship-flag__badge svg.icon--robot", 0
    assert_select "details.preship-flag[data-controller~=ai-flag][data-ai-flag-key-value=?]", "preship-ai-closed:#{@project.id}:soft", 1, "a close is remembered per project and level"
    assert_select ".preship-flag__panel", text: /Hackatime shows 0\.8 hours of your 3 hours as AI coding\. More than a third and the project gets rejected, and a rejected project can't be shipped again\./
    assert_select ".preship-flag__panel a[href=?]", docs_section_path("coding-time", anchor: "ai"), text: "How AI hours are counted"
  end

  test "at the detector's warning level the remembered-close key is the warning level, so a card closed at the soft level opens again" do
    remember("ai_share", :warn, { hackatime_share: 0.34, ai_hours: 1.0 })
    with_feature(:preship_warnings) { dashboard }
    assert_select "details.preship-flag[open][data-ai-flag-key-value=?]", "preship-ai-closed:#{@project.id}:warn", 1
  end

  test "no AI badge below a quarter, with the flag off, or when Hackatime would not say" do
    remember("ai_share", :ok, { hackatime_share: 0.2, ai_hours: 0.6 })
    with_feature(:preship_warnings) { dashboard }
    assert_select ".preship-flag", 0
    remember("ai_share", :warn, { hackatime_share: 0.4, ai_hours: 1.2 })
    dashboard
    assert_select ".preship-flag", 0
    remember("ai_share", :unchecked, { reason: "no Hackatime figure" })
    with_feature(:preship_warnings) { get dashboard_path }
    assert_select ".preship-flag", 0
  end

  # --- the flag split: preship_ai_warning is only the dashboard AI badge ---

  test "flag combinations: neither shows nothing, ai only shows the AI badge alone, the full flag shows both, both together the same" do
    remember("ai_share", :ok, { hackatime_share: 0.3, ai_hours: 0.9, commits: 3 })
    remember("commit_cadence", :warn, { reason: "no_commits", hours: 3.0, commits: 0 })
    dashboard
    assert_select ".preship-flag", 0
    assert_select ".next-step__row", text: /Commit and push/, count: 0
    with_feature(:preship_ai_warning) { dashboard }
    assert_select ".preship-flag", 1
    assert_select ".next-step__row", text: /Commit and push/, count: 0
    with_feature(:preship_warnings) { dashboard }
    assert_select ".preship-flag", 1
    assert_select ".next-step__row", text: /Commit and push/
    with_feature(:preship_warnings) { with_feature(:preship_ai_warning) { dashboard } }
    assert_select ".preship-flag", 1
    assert_select ".next-step__row", text: /Commit and push/
  end

  test "with only preship_ai_warning the dashboard and the warm job ask ai_share and nothing else" do
    Rails.cache.clear
    with_feature(:preship_ai_warning) do
      assert_equal %w[ai_share], Live.dashboard_keys(@user)
      assert_enqueued_with(job: Ships::WarmWarningsJob, args: [ @project.id, %w[ai_share] ]) { dashboard }
      asked = []
      stub_method(Live, :call, ->(_project, only:, **) { asked.concat(Array(only)); {} }) do
        Ships::WarmWarningsJob.perform_now(@project.id, %w[commit_cadence ai_share readme_content double_dip])
      end
      assert_equal %w[ai_share], asked
      assert_not Live.enabled?(@user)
    end
  end

  test "with only preship_ai_warning the ship form shows no warning and the server never refuses, even for a zip-only repository or a double claim" do
    Live.http = fake_github(files: %w[space-farm.zip])
    Live.double_claim = -> { raise "never asked" }
    calls = []
    Live.http = fake_github(files: %w[space-farm.zip], calls: calls)
    sign_in_as @user
    with_feature(:preship_ai_warning) do
      get new_project_ship_path(@project)
      assert_response :success
      assert_select "[data-testid=preship-zip], [data-testid=preship-readme], [data-testid=preship-playable]", 0
      assert_empty calls, "the ship form asks GitHub for no warning"
      assert_difference("Ship.count", 1) { post project_ships_path(@project), params: ship_params }
    end
  end

  test "neither flag: the warm job asks nothing" do
    asked = []
    stub_method(Live, :call, ->(_project, only:, **) { asked.concat(Array(only)); {} }) { Ships::WarmWarningsJob.perform_now(@project.id, %w[commit_cadence ai_share]) }
    assert_empty asked
    assert_equal [], Live.dashboard_keys(@user)
  end

  include ActiveJob::TestHelper
end
