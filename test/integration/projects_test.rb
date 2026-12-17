require "test_helper"

class ProjectsTest < ActionDispatch::IntegrationTest
  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @mine = Project.create!(user: @user, name: "Space Farm", kind: "game", idea: "Cows in space")
    @theirs = Project.create!(user: users(:new_user), name: "Secret Plans", kind: "tool", idea: "PRIVATE-IDEA-XYZ")
    @theirs_link = @theirs.hackatime_links.create!(user_id: users(:new_user).id, hackatime_project: "their-hackatime", link_method: "manual")
    @theirs_suggestion = @theirs.link_suggestions.create!(hackatime_project: "their-other")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def project_params(attrs = {}) = { project: { name: "New thing", kind: "app", idea: "An idea" }.merge(attrs) }

  # --- access ---

  test "signed-out visitors are sent home from every projects route" do
    get projects_path
    assert_redirected_to root_path
    get new_project_path
    assert_redirected_to root_path
    get link_projects_path
    assert_redirected_to root_path
    patch activate_project_path(@mine)
    assert_redirected_to root_path
    assert_equal 2, Project.count
  end

  test "users who have not finished onboarding are sent to onboarding" do
    sign_in_as users(:new_user)
    get projects_path
    assert_redirected_to onboarding_path
    assert_equal 1, users(:new_user).projects.count
  end

  test "there is no projects page: the address goes to the dashboard (a temporary redirect, keeping a message), and no link or menu names it" do
    sign_in_as @user
    get dashboard_path
    assert_select "a[href='#{projects_path}']", 0
    assert_select "a", text: /All projects|\AProjects\z/, count: 0
    get player_path(@user.public_slug)
    assert_select "a[href='#{projects_path}']", 0
    get projects_path
    assert_response :found
    assert_redirected_to dashboard_path
    patch activate_project_path(@mine)
    follow_redirect!
    assert_select ".flash", /Space Farm is now your active project/
  end

  test "/projects/:id has no page of its own and the catch-all does not swallow it" do
    sign_in_as @user
    get "/projects/#{@mine.id}"
    assert_response :not_found
  end

  # --- one user can never reach another's project ---

  test "another user's project is a 404 for every action and nothing changes" do
    sign_in_as @user
    before = [ @theirs.reload.attributes, @theirs_link.reload.attributes, @theirs_suggestion.reload.attributes ]

    get edit_project_path(@theirs)
    assert_response :not_found
    patch project_field_path(@theirs, "name"), params: { project: { name: "Hijacked" } }
    assert_response :not_found
    patch activate_project_path(@theirs)
    assert_response :not_found
    post project_hackatime_links_path(@theirs), params: { hackatime_link: { hackatime_project: "mine-now" } }
    assert_response :not_found
    delete project_hackatime_link_path(@theirs, @theirs_link)
    assert_response :not_found
    patch accept_project_link_suggestion_path(@theirs, @theirs_suggestion)
    assert_response :not_found
    patch decline_project_link_suggestion_path(@theirs, @theirs_suggestion)
    assert_response :not_found
    delete project_path(@theirs)
    assert_response :not_found

    assert_equal before, [ @theirs.reload.attributes, @theirs_link.reload.attributes, @theirs_suggestion.reload.attributes ]
    assert_equal 0, HackatimeLink.where(hackatime_project: "mine-now").count
  end

  test "ids from another project cannot be smuggled in through your own project's URL" do
    sign_in_as @user
    delete project_hackatime_link_path(@mine, @theirs_link)
    assert_response :not_found
    patch accept_project_link_suggestion_path(@mine, @theirs_suggestion)
    assert_response :not_found
    assert HackatimeLink.exists?(@theirs_link.id)
    assert @theirs_suggestion.reload.pending?
  end

  test "the project menu and the Hackatime pop-up never show another user's projects or suggestions" do
    sign_in_as @user
    get dashboard_path
    assert_response :success
    assert_select ".project-switch__item", text: /Space Farm/
    assert_not_includes response.body, "Secret Plans"
    assert_not_includes response.body, "PRIVATE-IDEA-XYZ"
    assert_not_includes response.body, "their-other"
    get link_project_path(@mine), headers: { "Turbo-Frame" => "new_project" }
    assert_not_includes response.body, "Secret Plans"
    assert_not_includes response.body, "their-other"
  end

  # --- create / edit ---

  test "status, active, guide_key and user_id cannot be set from the form" do
    sign_in_as @user
    patch project_field_path(@mine, "name"), params: { project: { name: "Renamed", user_id: users(:new_user).id, status: "archived", active: "0", guide_key: "sd" } }
    assert_equal [ @user.id, "Renamed", "active", true, nil ], @mine.reload.values_at(:user_id, :name, :status, :active, :guide_key)
  end

  test "editing and updating" do
    sign_in_as @user
    get edit_project_path(@mine)
    assert_response :success
    assert_select "#field_name", text: /Space Farm/
    get edit_project_field_path(@mine, "name")
    assert_select "input[name='project[name]'][value='Space Farm']"
    patch project_field_path(@mine, "name"), params: { project: { name: "Moon Farm" } }
    assert_redirected_to edit_project_path(@mine)
    assert_equal "Moon Farm", @mine.reload.name
    patch project_field_path(@mine, "name"), params: { project: { name: "x" * 61 } }
    assert_response :unprocessable_content
    assert_equal "Moon Farm", @mine.reload.name
  end

  # --- active, delete ---

  test "set active switches exactly one project" do
    other = Project.create!(user: @user, name: "Website")
    sign_in_as @user
    patch activate_project_path(other)
    assert_redirected_to dashboard_path
    assert_equal [ other.id ], @user.projects.where(active: true).pluck(:id)
    get dashboard_path
    assert_select ".project-switch__item--current", text: /Website/
  end

  test "deleting removes the project with its links and suggestions" do
    @mine.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm", link_method: "manual")
    @mine.link_suggestions.create!(hackatime_project: "other")
    sign_in_as @user
    delete project_path(@mine)
    assert_redirected_to dashboard_path
    assert_not Project.exists?(@mine.id)
    assert_equal 0, HackatimeLink.where(project_id: @mine.id).count
    assert_equal 0, LinkSuggestion.where(project_id: @mine.id).count
    assert Project.exists?(@theirs.id)
  end

  # --- Hackatime links ---

  test "linking and unlinking a Hackatime project by exact name" do
    sign_in_as @user
    post project_hackatime_links_path(@mine), params: { hackatime_link: { hackatime_project: "  space-farm  " } }
    assert_redirected_to edit_project_path(@mine)
    link = @mine.hackatime_links.sole
    assert_equal [ "space-farm", "manual" ], [ link.hackatime_project, link.link_method ]
    follow_redirect!
    assert_select "#field_hackatime .chip-name", "space-farm"

    delete project_hackatime_link_path(@mine, link)
    assert_redirected_to edit_project_path(@mine)
    assert_equal 0, @mine.hackatime_links.count
    assert @mine.link_suggestions.find_by!(hackatime_project: "space-farm").declined?, "unlinking is remembered so it is not auto-linked back"
  end

  test "link errors are friendly: blank, bad characters, too long, already linked elsewhere, limit" do
    other = Project.create!(user: @user, name: "Website")
    other.hackatime_links.create!(user_id: @user.id, hackatime_project: "taken", link_method: "manual")
    sign_in_as @user
    [ "", "<script>alert(1)</script>", "x" * 121 ].each do |bad|
      post project_hackatime_links_path(@mine), params: { hackatime_link: { hackatime_project: bad } }
      assert_redirected_to edit_project_path(@mine)
      follow_redirect!
      assert_select ".toast[data-category='error']", /Pick a Hackatime project from the list|Couldn't link/
    end
    post project_hackatime_links_path(@mine), params: { hackatime_link: { hackatime_project: "taken" } }
    follow_redirect!
    assert_select ".toast[data-category='error']", /taken is already linked to Website\. Unlink it there first/
    assert_equal 0, @mine.hackatime_links.count
    post project_hackatime_links_path(@mine), params: { hackatime_link: "oops" }
    assert_redirected_to edit_project_path(@mine)
  end

  test "typing a name that has a pending question answers it" do
    suggestion = @mine.link_suggestions.create!(hackatime_project: "space-farm-dev")
    sign_in_as @user
    post project_hackatime_links_path(@mine), params: { hackatime_link: { hackatime_project: "space-farm-dev" } }
    assert suggestion.reload.accepted?
  end

  # --- suggestions ---

  test "accepting a suggestion links it as confirmed; declining is remembered" do
    yes = @mine.link_suggestions.create!(hackatime_project: "space-farm-dev")
    no = @mine.link_suggestions.create!(hackatime_project: "space-farm-old")
    sign_in_as @user
    get link_project_path(@mine), headers: { "Turbo-Frame" => "new_project" }
    assert_select ".suggestion", 2
    assert_select ".suggestion__text", /space-farm-dev/

    patch accept_project_link_suggestion_path(@mine, yes), headers: { "Turbo-Frame" => "new_project" }
    assert_redirected_to dashboard_path
    assert_equal "confirmed", @mine.hackatime_links.find_by!(hackatime_project: "space-farm-dev").link_method
    patch decline_project_link_suggestion_path(@mine, no)
    assert no.reload.declined?
    assert_nil @mine.hackatime_links.find_by(hackatime_project: "space-farm-old")

    patch accept_project_link_suggestion_path(@mine, no)
    follow_redirect!
    assert_select ".toast[data-category='notice']", /already answered/
    assert_equal 1, @mine.hackatime_links.count
    get link_project_path(@mine), headers: { "Turbo-Frame" => "new_project" }
    assert_select ".suggestion", 0
  end

  test "accepting a suggestion for a name linked elsewhere in the meantime shows a friendly error" do
    other = Project.create!(user: @user, name: "Website")
    suggestion = @mine.link_suggestions.create!(hackatime_project: "shared")
    other.hackatime_links.create!(user_id: @user.id, hackatime_project: "shared", link_method: "manual")
    sign_in_as @user
    patch accept_project_link_suggestion_path(@mine, suggestion)
    follow_redirect!
    assert_select ".toast[data-category='error']", /already linked/
    assert suggestion.reload.pending?
  end

  test "project params are filtered from the request log" do
    io = StringIO.new
    old = ActionController::Base.logger
    ActionController::Base.logger = ActiveSupport::Logger.new(io)
    sign_in_as @user
    post projects_path, params: project_params(name: "LOGGED-NAME-123", idea: "LOGGED-IDEA-123", repo_url: "https://github.com/logged/repo-123", demo_url: "https://logged-demo-123.example.com")
    post project_hackatime_links_path(@mine), params: { hackatime_link: { hackatime_project: "logged-hackatime-123" } }
    assert_includes io.string, "Parameters:"
    %w[LOGGED-NAME-123 LOGGED-IDEA-123 repo-123 logged-demo-123 logged-hackatime-123].each { |secret| assert_not_includes io.string, secret }
  ensure
    ActionController::Base.logger = old
  end
end
