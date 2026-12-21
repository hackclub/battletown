require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

# The project's details (name, kind, idea, GitHub link, demo link, Hackatime projects) are one set of fields on the project edit page AND the
# ship page, saved by one path (Projects::SaveDetails, inside Ships::Submit when a ship is written): the rules are that bad details save
# nothing, good details are never lost because the ship was refused, and the ship's links are always the project's.
class ProjectDetailsFormTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include HackatimeHelper

  D = ->(day) { Date.new(2026, 11, day) }

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    @other = users(:new_user)
    @other.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @theirs = make_project(@other, name: "Secret Plans", hackatime: "secret-hackatime")
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    stop_fake_hackatime
  end

  def three_hours = (7..9).each { |day| code(@user, D[day], HOUR) }

  def details(**extra) = { name: "Space Farm 2", kind: "website", idea: "Cows, but on the web", repo_url: REPO, demo_url: "https://play.example.com/farm", based_on_tutorial: "false" }.merge(extra)

  def ship_post(project: details, ship: { description: "Built the cow physics." }, action: "submit", **extra)
    { project: project, ship: ship, ship_action: action }.merge(extra)
  end

  def serve_projects(names)
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => names.map { |name| { "name" => name, "total_seconds" => 60 } } } ] }
    connect_hackatime(@user)
    fake
  end

  def field_page(field, **params) = get(edit_project_field_path(@project, field, **params), headers: { "Turbo-Frame" => "field_#{field}" })

  def save_field(field, project_params = {}, **extra) = patch(project_field_path(@project, field), params: { project: project_params }.merge(extra))

  # --- the same fields on both pages ---

  test "the edit page's rows and the ship page carry the same details fields" do
    three_hours
    fields = lambda do |path|
      get path
      assert_response :success
      css_select("form [name^='project[']").map { |field| field["name"] }.sort
    end
    edit_fields = ProjectFieldsController::FIELDS.flat_map { |field| fields.call(edit_project_field_path(@project, field)) }.sort
    ship_fields = fields.call(new_project_ship_path(@project))
    assert_equal %w[project[demo_url] project[idea] project[kind] project[name] project[repo_url]], edit_fields
    # The ship page asks for the name, the two links and the tutorial question; the project's type and idea are edited on the edit page.
    assert_equal %w[project[based_on_tutorial] project[based_on_tutorial] project[demo_url] project[name] project[repo_url] project[tutorial_url]], ship_fields
    assert_select "input[type=checkbox][name='hackatime_link[hackatime_projects][]'][value=space-farm][checked]", 1
    assert_select "input[type=hidden][name='hackatime_link[managed]'][value='1']", 1
  end

  test "the git link says a ship needs it on the edit page too, and the project field is not confused with the ship's description" do
    get edit_project_field_path(@project, "repo_url")
    assert_select "label[for=project_repo_url]", "Git link (you need one to ship)"
    get edit_project_field_path(@project, "about")
    assert_select "label[for=project_idea]", "What is this project? (optional)"
    assert_select "#project-idea-hint", /what you built in each ship is written when you ship/
  end

  test "the name, the two links and the coding time are sections of the ship form" do
    three_hours
    get new_project_ship_path(@project)
    assert_select "#ship-item-name input[name='project[name]']", 1
    assert_select "#ship-item-code input[name='project[repo_url]']", 1
    assert_select "#ship-item-play input[name='project[demo_url]']", 1
    assert_select "#ship-item-coding", 1

    @project.update!(repo_url: REPO, demo_url: "https://play.example.com/farm")
    get new_project_ship_path(@project)
    assert_select "#ship-item-code input[name='project[repo_url]'][value=?]", REPO
    assert_select "#ship-item-play input[name='project[demo_url]'][value='https://play.example.com/farm']"
  end

  test "a refused save says what is wrong with the project's links, so it is never out of sight" do
    three_hours
    @project.update!(repo_url: REPO, demo_url: "https://play.example.com/farm")
    draft = submit_ship(@project, submit: false, description: "Built the cow physics.")
    get edit_ship_path(draft)
    assert_select ".projects-errors", 0

    patch ship_path(draft), params: ship_post(project: { repo_url: "not a link" }, action: "draft")
    assert_response :unprocessable_content
    assert_select ".projects-errors", 1, "a wrong project field is said at the top of the sheet"
  end

  test "a ship page with no coded time says how to start, naming the linked Hackatime project" do
    get new_project_ship_path(@project)
    assert_select ".ship-window", text: /Keep coding with Hackatime running on space-farm, then come back and ship it/
  end

  test "the hours line says what the dates are" do
    three_hours
    get new_project_ship_path(@project)
    assert_select ".ship-line", text: /3 hours · Not sent yet/
  end

  test "a draft's page says what you have so far, and a submitted ship says how to change it" do
    three_hours
    draft = submit_ship(@project, submit: false)
    get ship_path(draft)
    assert_select "#ship-facts-heading", "What you have so far"
    sent = Ships::Submit.call(project: @project, ship: draft, attributes: ship_attrs, submit: true)
    get ship_path(sent)
    assert_select "#ship-facts-heading", "What you sent"
    assert_select ".alert", /To change what you sent, withdraw it below and send it again/
  end

  test "the edit page's row forms are not multipart and never take a screenshot; the ship page's form posts to the ship address" do
    three_hours
    get edit_project_field_path(@project, "name")
    assert_select "form[action=?]:not([enctype])", project_field_path(@project, "name")
    assert_select "input[type=file]", 0
    get new_project_ship_path(@project)
    assert_select "form.ship-form[action=?]", project_ships_path(@project)
  end

  test "a multipart PATCH to the project is no upload path for the screenshot limits" do
    refute Rack::Attack.ship_upload?(Rack::Request.new(Rack::MockRequest.env_for("/projects/#{@project.id}/fields/name", method: "PATCH", "CONTENT_TYPE" => "multipart/form-data; boundary=x")))
    assert Rack::Attack.ship_upload?(Rack::Request.new(Rack::MockRequest.env_for("/projects/#{@project.id}/ships", method: "POST", "CONTENT_TYPE" => "multipart/form-data; boundary=x")))
  end

  # --- editing ---

  test "each row of the edit page saves its own detail, and the Hackatime row the links" do
    serve_projects([ "space-farm", "space-farm-api", "other" ])
    save_field("name", { name: "Space Farm 2" })
    save_field("about", { kind: "website", idea: "Cows, but on the web" })
    save_field("repo_url", { repo_url: REPO })
    save_field("demo_url", { demo_url: "https://play.example.com/farm" })
    patch project_field_path(@project, "hackatime"), params: { hackatime_link: { managed: "1", hackatime_projects: [ "space-farm", "space-farm-api" ] } }
    assert_redirected_to edit_project_path(@project)
    @project.reload
    assert_equal [ "Space Farm 2", "website", "Cows, but on the web", REPO, "https://play.example.com/farm" ], @project.values_at(:name, :kind, :idea, :repo_url, :demo_url)
    assert_equal [ "space-farm", "space-farm-api" ], @project.hackatime_project_names
  end

  test "saving details says which project was saved" do
    save_field("name", { name: "Space Farm 2" })
    follow_redirect!
    assert_select ".toast", "Saved Space Farm 2."
  end

  test "the edit form labels the name (optional) and the type, and both forms show examples (not a bare https://) in the link fields" do
    three_hours
    get edit_project_field_path(@project, "name")
    assert_select "label[for=project_name]", "Project name"
    assert_select "input#project_name[aria-required]", 0
    get edit_project_field_path(@project, "about")
    assert_select "label[for=project_kind]", "Type of project"
    get edit_project_field_path(@project, "demo_url")
    assert_select "input#project_demo_url[placeholder='https://your-project.example.com']", 1
    get edit_project_field_path(@project, "repo_url")
    assert_select "input#project_repo_url[placeholder='https://github.com/you/your-repo']", 1
    get new_project_ship_path(@project)
    assert_select "input#project_name", 1
    assert_select "input#project_demo_url[placeholder]", 1
    assert_select "input#project_repo_url[placeholder='https://github.com/you/your-project']", 1
  end

  test "a blank name on the edit page is saved: the project shows as Your project until it has a name" do
    save_field("name", { name: "  " })
    assert_response :see_other
    assert_equal "", @project.reload.name
    follow_redirect!
    assert_select ".toast", "Saved Your project."
    assert_select "h1", "Your project"
  end

  test "a name too long on the edit page says one thing to fix" do
    save_field("name", { name: "x" * 61 })
    assert_response :unprocessable_content
    assert_select "#project_name_error.field__error", /Name is too long/ # the error sits beside its field
    assert_select "input#project_name[aria-invalid=true][aria-describedby=project_name_error]"
  end

  test "the type is saved and shown: the Projects page no longer prints it, so the edit page's About row does" do
    get project_field_path(@project, "about"), headers: { "Turbo-Frame" => "field_about" }
    assert_select "#field_about", /Game/
  end

  test "unticking a Hackatime project unlinks it and remembers the no" do
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm-old", link_method: "manual")
    patch project_field_path(@project, "hackatime"), params: { hackatime_link: { managed: "1", shown: [ "space-farm", "space-farm-old" ], hackatime_projects: [ "space-farm" ] } }
    assert_equal [ "space-farm" ], @project.reload.hackatime_project_names
    assert @project.link_suggestions.find_by!(hackatime_project: "space-farm-old").declined?
  end

  test "the picker posts the names it shows, so a save can only unlink what the form listed" do
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm-old", link_method: "manual")
    get edit_project_field_path(@project, "hackatime")
    assert_select "input[type=hidden][name='hackatime_link[shown][]']", 2
    assert_select "input[type=hidden][name='hackatime_link[shown][]'][value=space-farm-old]", 1
  end

  test "a stale form does not unlink a project that was linked after the page loaded" do
    # The page was built when only space-farm was linked and listed; another tab then linked space-farm-late.
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm-late", link_method: "manual")
    patch project_field_path(@project, "hackatime"), params: { hackatime_link: { managed: "1", shown: [ "space-farm" ], hackatime_projects: [ "space-farm" ] } }
    assert_redirected_to edit_project_path(@project)
    assert_equal [ "space-farm", "space-farm-late" ], @project.reload.hackatime_project_names
    assert_nil @project.link_suggestions.find_by(hackatime_project: "space-farm-late"), "and it is not remembered as declined"
    # a form that says nothing about what it showed removes nothing either
    patch project_field_path(@project, "hackatime"), params: { hackatime_link: { managed: "1", hackatime_projects: [ "space-farm" ] } }
    assert_equal [ "space-farm", "space-farm-late" ], @project.reload.hackatime_project_names
  end

  test "the ship page's details form is as careful as the edit page about a link made after it loaded" do
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm-late", link_method: "manual")
    post project_ships_path(@project), params: { project: { name: "Space Farm" }, ship_action: "details", hackatime_link: { managed: "1", shown: [ "space-farm" ], hackatime_projects: [ "space-farm" ] } }
    assert_equal [ "space-farm", "space-farm-late" ], @project.reload.hackatime_project_names
  end

  test "a row that is not the Hackatime row never changes the links" do
    save_field("name", { name: "Space Farm 2" }, hackatime_link: { managed: "1", hackatime_projects: [] })
    assert_redirected_to edit_project_path(@project)
    assert_equal [ "space-farm" ], @project.reload.hackatime_project_names
  end

  test "a bad detail or a bad link saves nothing at all" do
    other = make_project(@user, name: "Other", hackatime: "taken")
    save_field("repo_url", { repo_url: "https://gitlab.com/a" })
    assert_response :unprocessable_content
    assert_select "#project_repo_url_error", /Git link should be a link to your repository/
    assert_select "input[name='project[repo_url]'][value=?]", "https://gitlab.com/a" # what was typed is kept
    assert_nil @project.reload.repo_url

    patch project_field_path(@project, "hackatime"), params: { hackatime_link: { managed: "1", hackatime_projects: [ "space-farm", "taken" ] } }
    assert_response :unprocessable_content
    assert_select "[role=alert], .field__error, .projects-errors", text: /taken is already linked to #{other.name}/
    assert_equal [ "space-farm" ], @project.reload.hackatime_project_names
  end

  test "the picker lists the project's own links first, ticked, then the ones Hackatime offers, minus other projects' names" do
    make_project(@user, name: "Other", hackatime: "taken")
    serve_projects([ "space-farm", "zeta", "alpha", "taken" ])
    get edit_project_field_path(@project, "hackatime")
    boxes = css_select("input[name='hackatime_link[hackatime_projects][]']")
    assert_equal [ "space-farm", "alpha", "zeta" ], boxes.map { |box| box["value"] }
    assert_equal [ true, false, false ], boxes.map { |box| box["checked"].present? }
    assert_select "#hackatime-rules-hint", 0 # the edit page leaves the notes about what counts to the ship page
  end

  # --- the ship page ---

  test "submitting saves the details, the links and the ship together, and the ship's links are the project's" do
    serve_projects([ "space-farm" ])
    three_hours
    assert_difference -> { Ship.count }, 1 do
      post project_ships_path(@project), params: ship_post.merge(hackatime_link: { managed: "1", hackatime_projects: [ "space-farm" ] })
    end
    ship = Ship.last
    assert_redirected_to ship_path(ship)
    @project.reload
    assert_equal [ "Space Farm 2", REPO ], [ @project.name, @project.repo_url ]
    assert_equal [ "submitted", REPO, "https://play.example.com/farm", "Built the cow physics." ], ship.values_at(:status, :repo_url, :demo_url, :description)
    assert_equal 3 * HOUR, ship.coded_seconds
  end

  test "a link ticked on the ship page counts toward that same ship" do
    @project.hackatime_links.destroy_all
    code(@user, D[7], 2 * HOUR, hackatime: "another-name")
    serve_projects([ "another-name" ])
    get new_project_ship_path(@project)
    assert_select "form.details-form", 1, "nothing linked: only the details are saved here"
    assert_select "form.ship-form", 0

    post project_ships_path(@project), params: { project: details, ship_action: "details", hackatime_link: { managed: "1", hackatime_projects: [ "another-name" ] } }
    assert_redirected_to new_project_ship_path(@project)
    assert_equal [ "another-name" ], @project.reload.hackatime_project_names
    assert_equal "Space Farm 2", @project.name
    follow_redirect!
    assert_select ".toast", /Details saved/
    assert_select "form.ship-form", 1, "the ship form appears once there is time to ship"
    assert_select ".ship-line", /2 hours · Not sent yet/

    post project_ships_path(@project), params: ship_post.merge(hackatime_link: { managed: "1", hackatime_projects: [ "another-name" ] })
    ship = Ship.last
    assert_equal [ "another-name" ], ship.hackatime_projects
  end

  test "bad project details save nothing, not even a draft, and every problem shows together" do
    three_hours
    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: ship_post(project: details(name: "x" * 61, demo_url: "http://nope.example"), ship: { description: "" })
    end
    assert_response :unprocessable_content
    assert_select ".projects-errors li", text: /Name/
    assert_select ".projects-errors li", text: /Demo link should be a full link/
    assert_select ".projects-errors li", text: /Description needs a few words/
    assert_equal [ "Space Farm", nil ], @project.reload.values_at(:name, :repo_url)
  end

  test "good details are kept when the ship cannot be written, and the page says so" do
    three_hours
    post project_ships_path(@project), params: ship_post(ship: { description: "" })
    assert_response :unprocessable_content
    assert_select ".projects-errors li", text: /Description needs a few words/
    assert_select ".projects-errors [data-title]", /This ship was not sent yet\. Your project details were saved/ # not a green all-is-well line: the ship itself failed
    assert_select ".alert[data-variant=success]", 0
    assert_select ".alert[role=status]", text: /Your project details were saved/, count: 0 # said once, in the box's title
    assert_select "input[name='project[name]'][value='Space Farm 2']"
    assert_equal [ "Space Farm 2", REPO ], @project.reload.values_at(:name, :repo_url)
    assert_equal 0, Ship.count

    @project.update_columns(name: "Space Farm")
    HourEntry.delete_all
    post project_ships_path(@project), params: ship_post
    assert_response :unprocessable_content
    assert_select ".ship-window", text: /No coded time/
    assert_equal "Space Farm 2", @project.reload.name, "refused for no coded time, the details still went in"
  end

  test "a draft keeps the project and the ship consistent, and continuing it edits the same fields" do
    three_hours
    post project_ships_path(@project), params: ship_post(ship: { description: "" }, action: "draft")
    draft = Ship.last
    assert_equal [ "draft", REPO ], draft.values_at(:status, :repo_url)
    assert_equal "Space Farm 2", @project.reload.name

    get edit_ship_path(draft)
    assert_select "input[name='project[name]'][value='Space Farm 2']"
    assert_select "input[name='project[repo_url]'][value=?]", REPO

    patch ship_path(draft), params: ship_post(project: details(repo_url: "https://github.com/octo/space-farm-v2", idea: "Updated"), ship: { description: "Now with cows" })
    assert_redirected_to ship_path(draft)
    draft.reload
    @project.reload
    assert_equal "submitted", draft.status
    assert_equal "https://github.com/octo/space-farm-v2", @project.repo_url
    assert_equal @project.repo_url, draft.repo_url
    assert_equal "Updated", @project.idea
  end

  test "an older form that sends ship[repo_url] still works and updates the project's link" do
    three_hours
    @project.update!(based_on_tutorial: false) # the old tab cannot send the tutorial answer: the project's earlier one is used
    post project_ships_path(@project), params: { ship: { description: "Old tab", repo_url: REPO, demo_url: "https://old.example.com" }, ship_action: "submit" }
    ship = Ship.last
    assert_equal "submitted", ship.status
    assert_equal [ REPO, "https://old.example.com" ], @project.reload.values_at(:repo_url, :demo_url)
    assert_equal [ REPO, "https://old.example.com" ], ship.values_at(:repo_url, :demo_url)
  end

  test "a post with no project fields at all ships with the project's own links" do
    @project.update!(repo_url: REPO, based_on_tutorial: false)
    three_hours
    post project_ships_path(@project), params: { ship: { description: "Just words" }, ship_action: "submit" }
    assert_equal REPO, Ship.last.repo_url
  end

  test "a submitted ship keeps its snapshot when the project changes afterwards" do
    three_hours
    post project_ships_path(@project), params: ship_post
    ship = Ship.last
    save_field("repo_url", { repo_url: "https://github.com/octo/renamed" })
    assert_redirected_to edit_project_path(@project)
    assert_equal REPO, ship.reload.repo_url
    assert_equal "https://github.com/octo/renamed", @project.reload.repo_url
  end

  test "the saved-details-only post is rejected cleanly when the details are bad" do
    @project.hackatime_links.destroy_all
    post project_ships_path(@project), params: { project: details(name: "x" * 61), ship_action: "details" }
    assert_response :unprocessable_content
    assert_select ".projects-errors li", /Name/
    assert_equal "Space Farm", @project.reload.name
  end

  test "none of it reaches another person's project" do
    before = @theirs.reload.attributes
    patch project_path(@theirs), params: { project: details, hackatime_link: { managed: "1", hackatime_projects: [] } }
    assert_response :not_found
    post project_ships_path(@theirs), params: ship_post
    assert_response :not_found
    post project_ships_path(@theirs), params: { project: details, ship_action: "details" }
    assert_response :not_found
    assert_equal before, @theirs.reload.attributes
    assert_equal [ "secret-hackatime" ], @theirs.hackatime_project_names
  end

  test "project fields and Hackatime names are not written to the request log" do
    three_hours
    io = StringIO.new
    old = ActionController::Base.logger
    ActionController::Base.logger = ActiveSupport::Logger.new(io)
    begin
      post project_ships_path(@project), params: ship_post(project: details(name: "LOGGED-NAME-9", idea: "LOGGED-IDEA-9", repo_url: "https://github.com/logged/repo-9"))
      post project_ships_path(@project), params: { project: details, ship_action: "details", hackatime_link: { managed: "1", hackatime_projects: [ "logged-hackatime-9" ] } }
    ensure
      ActionController::Base.logger = old
    end
    assert_includes io.string, "Parameters:"
    %w[LOGGED-NAME-9 LOGGED-IDEA-9 repo-9 logged-hackatime-9].each { |secret| assert_not_includes io.string, secret }
  end
end
