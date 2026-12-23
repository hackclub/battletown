require "application_system_test_case"
require_relative "../support/ships_test_support"

# The tutorial question in a real browser: choosing "Yes" shows the explanation and the link and makes the explanation required; "No" hides them again.
# (Request tests cover the markup and what the server demands: test/integration/tutorial_guard_test.rb. Without JavaScript the same fields are simply always
# on the page, which those tests check.)
class TutorialGuardSystemTest < ApplicationSystemTestCase
  include ShipsTestSupport

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit root_path
    page.execute_script(<<~JS)
      const form = document.createElement("form")
      form.method = "post"
      form.action = "/auth/hack_club"
      const token = document.createElement("input")
      token.type = "hidden"
      token.name = "authenticity_token"
      token.value = document.querySelector("meta[name=csrf-token]")?.content || ""
      form.append(token)
      document.body.append(form)
      form.submit()
    JS
    assert_current_path dashboard_path
  end

  # The form keeps Submit off until everything is done, so the server's own answers (for an old tab or a script) are reached by switching it on.
  def force_submit
    page.execute_script("document.querySelectorAll(\"input[type=checkbox][name^='confirm']\").forEach((box) => { box.checked = true }); const button = document.querySelector('.ship-side .ship-submit'); button.disabled = false; button.form.requestSubmit(button)")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "yes shows and requires the explanation, no hides it again, and the rule is always visible" do
    visit new_project_ship_path(@project)
    assert_text(/a tutorial followed exactly as written can.t be shipped\./i)
    assert_no_selector "#ship_made_it_own", visible: :visible # nothing answered yet: the detail is tucked away
    assert_no_selector "#project_tutorial_url", visible: :visible

    choose "Yes, I started from one"
    assert_selector "#ship_made_it_own", visible: :visible
    assert_selector "#project_tutorial_url", visible: :visible
    assert_selector "#ship_made_it_own[required]"
    fill_in "ship_made_it_own", with: "a b  c"
    assert_text "5 so far, 115 more to go."

    choose "No, it is my own idea"
    assert_no_selector "#ship_made_it_own", visible: :visible
    assert_no_selector "#ship_made_it_own[required]", visible: :all
  end

  test "a yes with a short explanation is saved as it is typed, and comes back with the answer kept and the box open" do
    visit new_project_ship_path(@project)
    fill_in "ship_description", with: "Cows with physics"
    choose "Yes, I started from one"
    fill_in "ship_made_it_own", with: "x" * 130
    sleep 2.5 # the autosave waits a moment after the last keystroke
    assert_current_path(%r{\A/ships/\d+/edit\z}, wait: 10) # the first autosave made the draft
    visit current_path
    assert_selector "#ship-item-tutorial[data-state='done']" # answered and explained: it is a Done row, opened with Change
    find("#ship-item-tutorial .ship-item__change").click
    assert_checked_field "Yes, I started from one"
    assert_selector "#ship_made_it_own", visible: :visible
    assert_equal "x" * 130, find("#ship_made_it_own").value
  end

  test "the server's 'you have N characters' line goes as soon as the player types, so it never contradicts the live count" do
    visit new_project_ship_path(@project)
    fill_in "project_repo_url", with: REPO
    fill_in "project_demo_url", with: "https://play.example.com/farm"
    fill_in "ship_description", with: "Cows with physics"
    choose "Yes, I started from one"
    fill_in "ship_made_it_own", with: "I changed the colors."
    force_submit
    assert_selector "#tutorial-own-error", text: /you have 21/
    assert_selector "#ship_made_it_own[aria-invalid=true]"

    fill_in "ship_made_it_own", with: "y" * 150
    assert_no_selector "#tutorial-own-error"
    assert_no_selector "#ship_made_it_own[aria-invalid=true]"
    assert_text "150 so far, enough."
  end

  test "picking an answer drops the 'tell us whether' line" do
    visit new_project_ship_path(@project)
    fill_in "project_repo_url", with: REPO
    fill_in "project_demo_url", with: "https://play.example.com/farm"
    fill_in "ship_description", with: "Cows with physics"
    force_submit
    assert_selector "#tutorial-answer-error"
    choose "No, it is my own idea"
    assert_no_selector "#tutorial-answer-error"
  end
end
