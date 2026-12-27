require "test_helper"
require_relative "../support/ships_test_support"

# The reviewer's notes on the project's last ship, when it needed changes, are a list to tick on the next ship's form: every one before it is sent.
class ShipReviewerNotesTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  TODOS = [ "Make the demo link open the game", "Add a README to the repository" ].freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    @reviewer = users(:new_user)
    @reviewer.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    (7..9).each { |day| code(@user, D[day], 3600) }
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def reject_last(todos = TODOS)
    ship = submit_ship(@project)
    Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: todos)
    ship
  end

  def form(action: "submit", done: nil)
    params = { ship: { description: "Fixed both." }, project: { repo_url: REPO, demo_url: "https://play.example.com/farm", based_on_tutorial: "false" }, ship_action: action }
    params[:notes_done] = done if done
    params
  end

  test "the form lists each to-do from the ship that needed changes as a box to tick, with the to-do as its label, on a plain new ship and on fix and ship again" do
    rejected = reject_last
    sign_in
    [ new_project_ship_path(@project), new_project_ship_path(@project, from: rejected.id) ].each do |path|
      get path
      assert_select "fieldset.reviewer-notes legend", "Did you do these?"
      assert_select "fieldset.reviewer-notes input[type=checkbox][name='notes_done[]']", 2
      assert_select "fieldset.reviewer-notes label", text: "Make the demo link open the game"
      assert_select "fieldset.reviewer-notes label", text: "Add a README to the repository"
      assert_select "fieldset.reviewer-notes label", text: /Done:/, count: 0
      assert_select "fieldset.reviewer-notes blockquote", 0
      assert_select "fieldset.reviewer-notes input[checked]", 0
    end
  end

  test "sending the ship is refused while a note is unticked: nothing is sent, the error is beside the list and in the summary, and ticks stay" do
    reject_last
    sign_in
    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: form(done: [ "1" ])
    end
    assert_response :unprocessable_content
    assert_select "fieldset.reviewer-notes .field__error", text: /Tick each thing the reviewer asked/
    assert_select ".projects-errors li", text: /Tick each thing the reviewer asked/
    assert_select "fieldset.reviewer-notes input#reviewer-note-1[checked]", 1
    assert_select "fieldset.reviewer-notes input#reviewer-note-0[checked]", 0
    assert_select "textarea[name='ship[description]']", text: /Fixed both/

    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: form
    end
    assert_response :unprocessable_content
  end

  test "sending the ship works once every note is ticked" do
    reject_last
    sign_in
    assert_difference -> { Ship.where(status: "submitted").count }, 1 do
      post project_ships_path(@project), params: form(done: %w[0 1])
    end
    assert_response :see_other
  end

  test "a draft does not need the notes ticked, and sending that draft later does" do
    reject_last
    sign_in
    assert_difference -> { Ship.where(status: "draft").count }, 1 do
      post project_ships_path(@project), params: form(action: "draft")
    end
    draft = Ship.where(status: "draft").last
    get edit_ship_path(draft)
    assert_select "fieldset.reviewer-notes input[type=checkbox]", 2, "the draft's form still asks, about the ship before it that needed changes"

    patch ship_path(draft), params: form
    assert_response :unprocessable_content
    assert_equal "draft", draft.reload.status
    patch ship_path(draft), params: form(done: %w[0 1])
    assert_equal "submitted", draft.reload.status
  end

  test "no list when the last ship was not sent back for changes" do
    submit_ship(@project).tap { |ship| Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: TODOS) }
    later = submit_ship(@project)
    Ships::Withdraw.call(ship: later)
    sign_in
    get new_project_ship_path(@project)
    assert_select "fieldset.reviewer-notes", 1, "a withdrawn ship is not a later ship"

    Ship.where(id: later.id).update_all(status: "approved", approved_seconds: 3600, reviewed_at: Time.current, reviewer_id: @reviewer.id, rejection_reason: nil)
    get new_project_ship_path(@project)
    assert_select "fieldset.reviewer-notes", 0

    post project_ships_path(@project), params: form
    assert_no_match(/Tick each thing the reviewer asked/, response.body, "the notes never block a project whose last ship was not sent back")
  end

  test "no list on a project with no ships" do
    sign_in
    get new_project_ship_path(@project)
    assert_select "fieldset.reviewer-notes", 0
  end

  test "free-text notes are quoted above one box, never cut into sentences" do
    paragraph = "The demo link opens a blank page. Please check it on a phone. Also the README is empty."
    ship = submit_ship(@project)
    Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: paragraph)
    ship.update_columns(status: "changes_needed", hours_spent: false) # a paragraph written before the to-do list existed
    sign_in
    get new_project_ship_path(@project)
    assert_select "fieldset.reviewer-notes blockquote", text: paragraph
    assert_select "fieldset.reviewer-notes input[type=checkbox]", 1
    assert_select "fieldset.reviewer-notes label", text: "I did what the reviewer asked"

    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: form
    end
    assert_response :unprocessable_content
    assert_difference -> { Ship.where(status: "submitted").count }, 1 do
      post project_ships_path(@project), params: form(done: %w[0])
    end
  end

  test "a project whose last ship was rejected has no form, no list and no way to ship" do
    ship = submit_ship(@project)
    Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: "This is not a real project")
    sign_in
    get new_project_ship_path(@project)
    assert_response :success
    assert_select "form.ship-form", 0
    assert_select "fieldset.reviewer-notes", 0
    assert_select "h2", text: "This project was rejected"
    assert_select ".alert[data-variant=destructive]", text: /This is not a real project/
    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: form
      post project_ships_path(@project), params: form(action: "draft")
    end
    assert_response :unprocessable_content
    assert_select "h2", text: "This project was rejected"
  end

  test "a to-do with a line break shows the break on the form, and ticking its box by position sends the ship, however the browser writes the break" do
    todos = [ "Make the demo link open the game\nand say which browser", "Add a README to the repository" ]
    reject_last(todos)
    sign_in
    get new_project_ship_path(@project)
    assert_select "fieldset.reviewer-notes label[for=reviewer-note-0] span br", 1
    assert_select "fieldset.reviewer-notes label[for=reviewer-note-0]", text: /Make the demo link open the game\s*and say which browser/
    assert_select "fieldset.reviewer-notes label[for=reviewer-note-1] br", 0

    # The boxes carry no text, only their position, so a "\r\n" in the label (what a browser posts for a newline in a value) cannot make a tick not count.
    assert_select "fieldset.reviewer-notes input[type=checkbox][name='notes_done[]'][value='0']", 1
    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: form(done: [ "1" ])
    end
    assert_response :unprocessable_content
    assert_select "fieldset.reviewer-notes br", 1, "the break is still shown when the form comes back"
    assert_difference -> { Ship.where(status: "submitted").count }, 1 do
      post project_ships_path(@project), params: form(done: %w[0 1])
    end
    assert_response :see_other
  end
end
