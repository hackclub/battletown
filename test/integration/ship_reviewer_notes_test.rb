require "test_helper"
require_relative "../support/ships_test_support"

# The reviewer's notes on the project's last ship, when it was rejected, are a list to tick on the next ship's form: every one before it is sent.
class ShipReviewerNotesTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  NOTES = "The demo link does not open. Please add a README to the repository."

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

  def reject_last(reason = NOTES)
    ship = submit_ship(@project)
    Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: reason)
    ship
  end

  def form(action: "submit", done: nil)
    params = { ship: { description: "Fixed both." }, project: { repo_url: REPO, demo_url: "https://play.example.com/farm", based_on_tutorial: "false" }, ship_action: action }
    params[:notes_done] = done if done
    params
  end

  test "the form lists each note from the rejected ship as a box to tick, on a plain new ship and on fix and ship again" do
    rejected = reject_last
    sign_in
    [ new_project_ship_path(@project), new_project_ship_path(@project, from: rejected.id) ].each do |path|
      get path
      assert_select "fieldset.reviewer-notes legend", "From the reviewer"
      assert_select "fieldset.reviewer-notes input[type=checkbox][name='notes_done[]']", 2
      assert_select "fieldset.reviewer-notes label", text: "Done: The demo link does not open."
      assert_select "fieldset.reviewer-notes label", text: "Done: Please add a README to the repository."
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
    assert_select "fieldset.reviewer-notes .field__error", text: /Tick each note from the reviewer/
    assert_select ".projects-errors li", text: /Tick each note from the reviewer/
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
    assert_select "fieldset.reviewer-notes input[type=checkbox]", 2, "the draft's form still asks, about the rejected ship before it"

    patch ship_path(draft), params: form
    assert_response :unprocessable_content
    assert_equal "draft", draft.reload.status
    patch ship_path(draft), params: form(done: %w[0 1])
    assert_equal "submitted", draft.reload.status
  end

  test "no list when the last ship was not rejected" do
    submit_ship(@project).tap { |ship| Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: NOTES) }
    later = submit_ship(@project)
    Ships::Withdraw.call(ship: later)
    sign_in
    get new_project_ship_path(@project)
    assert_select "fieldset.reviewer-notes", 1, "a withdrawn ship is not a later ship"

    Ship.where(id: later.id).update_all(status: "approved", approved_seconds: 3600, reviewed_at: Time.current, reviewer_id: @reviewer.id, rejection_reason: nil)
    get new_project_ship_path(@project)
    assert_select "fieldset.reviewer-notes", 0

    post project_ships_path(@project), params: form
    assert_no_match(/Tick each note from the reviewer/, response.body, "the notes never block a project whose last ship was not rejected")
  end

  test "no list on a project with no ships" do
    sign_in
    get new_project_ship_path(@project)
    assert_select "fieldset.reviewer-notes", 0
  end

  test "the notes are split into items: a quick reason, a list, sentences, and one item when splitting would mangle it" do
    preset = Ships::Config.current.rejection_reasons.first
    assert_equal [ preset, "Please add the README file." ], Ships::ReviewerNotes.items("#{preset}: Please add the README file.")
    assert_equal [ preset ], Ships::ReviewerNotes.items(preset)
    assert_equal [ "Fix the demo link", "Add a README file" ], Ships::ReviewerNotes.items("- Fix the demo link - Add a README file")
    assert_equal [ "Fix the demo link", "Add a README file" ], Ships::ReviewerNotes.items("1. Fix the demo link 2. Add a README file")
    assert_equal [ "Use more art, e.g. your own sprites. Then ship again." ], Ships::ReviewerNotes.items("Use more art, e.g. your own sprites. Then ship again.")
    assert_equal [ "Fix it. Ok." ], Ships::ReviewerNotes.items("Fix it. Ok."), "a piece that short stays with the rest"
    assert_equal [ "One long paragraph that never ends so it stays one item" ], Ships::ReviewerNotes.items("One long paragraph that never ends so it stays one item")
    assert_equal [], Ships::ReviewerNotes.items(nil)
  end
end
