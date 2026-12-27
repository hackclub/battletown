require "test_helper"
require_relative "../support/admin_sign_in"

# The project edit page saves one row at a time (ProjectFieldsController): each field's form in its own Turbo Frame, a save through
# Projects::SaveDetails with only that field's attributes, and a plain-page fallback without JavaScript.
class ProjectFieldsTest < ActionDispatch::IntegrationTest
  include AdminSignIn

  FRAME = { "Turbo-Frame" => "field_%s" }.freeze
  STREAM = { "Accept" => "text/vnd.turbo-stream.html, text/html" }.freeze

  setup do
    @user = users(:onboarded)
    @project = Project.create!(user: @user, name: "Space Farm", kind: "game", idea: "Cows", repo_url: "https://github.com/octo/space-farm", demo_url: "https://example.com/farm")
    @project.hackatime_links.create!(user: @user, hackatime_project: "space-farm", link_method: "manual")
    sign_in_as @user
  end

  def frame_headers(field, extra = {}) = { "Turbo-Frame" => "field_#{field}" }.merge(extra)

  test "each row's form loads into its own frame, and is a small page of its own without one" do
    ProjectFieldsController::FIELDS.each do |field|
      get edit_project_field_path(@project, field), headers: frame_headers(field)
      assert_response :success
      assert_select "turbo-frame#field_#{field} form[action=?]", project_field_path(@project, field)
      assert_select "turbo-frame#field_#{field} .btn[data-variant=primary][data-size=sm]", 1 # the row's own Save
      get edit_project_field_path(@project, field)
      assert_select "h1", ProjectsHelper::EDIT_FIELD_LABELS.fetch(field)
      assert_select "a[href=?]", edit_project_path(@project)
    end
    assert_select "input[name='hackatime_link[hackatime_projects][]'][value=space-farm][checked]", 0 # the page for the last field, about, has no list
  end

  test "Cancel loads the row read, and the read address is a redirect to the edit page without a frame" do
    get project_field_path(@project, "name"), headers: frame_headers("name")
    assert_select "turbo-frame#field_name .edit-row__value", "Space Farm"
    get project_field_path(@project, "name")
    assert_redirected_to edit_project_path(@project)
  end

  test "saving a field answers with the row read again, the head and the shipping line redrawn, and a polite announcement" do
    patch project_field_path(@project, "repo_url"), params: { project: { repo_url: "github.com/me/repo.git/" } }, headers: STREAM
    assert_response :success
    assert_equal "https://github.com/me/repo", @project.reload.repo_url
    assert_select "turbo-stream[action=replace][target=field_repo_url] .settings-saved", /Saved/
    assert_select "turbo-stream[action=replace][target=edit-head]"
    assert_select "turbo-stream[action=replace][target=edit-shipping]"
    assert_select "turbo-stream[action=update][target=edit-status] template", /Saved git link\./
  end

  test "without JavaScript a save goes back to the edit page with the notice" do
    patch project_field_path(@project, "name"), params: { project: { name: "Moon Farm" }, from: "dashboard" }
    assert_redirected_to edit_project_path(@project, from: "dashboard")
    assert_equal "Saved Moon Farm.", flash[:notice]
    assert_equal "Moon Farm", @project.reload.name
  end

  test "a field changes only its own attributes" do
    patch project_field_path(@project, "name"), params: { project: { name: "Moon Farm", repo_url: "https://github.com/x/y", kind: "tool", idea: "Hijack" } }, headers: STREAM
    @project.reload
    assert_equal [ "Moon Farm", "https://github.com/octo/space-farm", "game", "Cows" ], [ @project.name, @project.repo_url, @project.kind, @project.idea ]
    patch project_field_path(@project, "about"), params: { project: { kind: "tool", idea: "A tool", name: "Nope" } }, headers: STREAM
    @project.reload
    assert_equal [ "Moon Farm", "tool", "A tool" ], [ @project.name, @project.kind, @project.idea ]
  end

  test "only the Hackatime row links and unlinks, and the other rows never touch the links" do
    patch project_field_path(@project, "name"), params: { project: { name: "Moon" }, hackatime_link: { managed: "1", hackatime_projects: [] } }, headers: STREAM
    assert_equal %w[space-farm], @project.reload.hackatime_project_names
    patch project_field_path(@project, "hackatime"), params: { hackatime_link: { managed: "1", shown: %w[space-farm], hackatime_projects: %w[space-farm rust-cli] } }, headers: STREAM
    assert_equal %w[space-farm rust-cli], @project.reload.hackatime_project_names
    patch project_field_path(@project, "hackatime"), params: { hackatime_link: { managed: "1", shown: %w[space-farm rust-cli], hackatime_projects: %w[rust-cli] } }, headers: STREAM
    assert_equal %w[rust-cli], @project.reload.hackatime_project_names
    assert_select "turbo-stream[target=field_hackatime] .chip-name", "rust-cli"
  end

  test "a failing save keeps what was typed, shows the error beside its field in the same row, and changes nothing" do
    patch project_field_path(@project, "name"), params: { project: { name: "x" * 61 } }, headers: frame_headers("name", STREAM)
    assert_response :unprocessable_content
    assert_select "turbo-frame#field_name input#project_name[value=?][aria-invalid=true]", "x" * 61
    assert_select "turbo-frame#field_name #project_name_error", /Name is too long/
    assert_select "input#project_name[autofocus][aria-describedby~=project_name_error]"
    patch project_field_path(@project, "repo_url"), params: { project: { repo_url: "https://example.com/not-a-repo" } }, headers: frame_headers("repo_url", STREAM)
    assert_response :unprocessable_content
    assert_select "#project_repo_url_error", /Git link should be a link to your repository/
    assert_select "input#project_repo_url[value=?]", "https://example.com/not-a-repo"
    patch project_field_path(@project, "demo_url"), params: { project: { demo_url: "http://example.com" } }, headers: frame_headers("demo_url", STREAM)
    assert_select "#project_demo_url_error", /should be a full link starting with https/
    assert_equal [ "Space Farm", "https://github.com/octo/space-farm" ], @project.reload.values_at(:name, :repo_url)
  end

  test "clearing a link clears it, and the row then says it is needed to ship" do
    patch project_field_path(@project, "demo_url"), params: { project: { demo_url: "" } }, headers: STREAM
    assert_nil @project.reload.demo_url
    assert_select "turbo-stream[target=field_demo_url]", text: /Not added yet. Needed to ship./
    assert_select "turbo-stream[target=field_demo_url] a.edit-row__button", "Add"
  end

  test "someone else's project and a field that is not one are a 404" do
    theirs = Project.create!(user: users(:new_user), name: "Secret")
    get edit_project_field_path(theirs, "name")
    assert_response :not_found
    patch project_field_path(theirs, "name"), params: { project: { name: "Mine now" } }
    assert_response :not_found
    assert_equal "Secret", theirs.reload.name
    get "/projects/#{@project.id}/fields/status/edit"
    assert_response :not_found
  end

  test "signed out is sent to sign in" do
    reset!
    get edit_project_field_path(@project, "name")
    assert_response :redirect
  end
end
