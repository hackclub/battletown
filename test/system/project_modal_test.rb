require "application_system_test_case"

# The "Add a project" modal in a real browser: the dialog opens from the dashboard, Escape and a click on the backdrop close it,
# a problem stays inside it, and a saved project lands on the dashboard. (Request tests cover the markup: test/integration/project_modal_test.rb.)
class ProjectModalSystemTest < ApplicationSystemTestCase
  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.projects.destroy_all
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

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "the button opens a dialog with the name focused, and Escape closes it again" do
    click_link "Add a project"
    assert_selector "dialog.modal[open] h2#modal-title", text: "Add a project"
    assert_selector "dialog.modal[open] input#project_name:focus" # waits for the focus rather than reading it the instant the dialog opens
    page.send_keys(:escape)
    assert_no_selector "dialog.modal[open]"
    assert_selector "dialog.modal turbo-frame#new_project .modal__loading", visible: :all, text: "Loading", wait: 1
  end

  test "without a Hackatime connection the Hackatime control is a dropdown that stays shut and says how to connect" do
    click_link "Add a project"
    assert_selector "dialog.modal[open] summary[aria-disabled=true]", text: "Connect Hackatime to choose projects"
    assert_no_selector "dialog.modal input[name='hackatime_link[hackatime_project]']"
    find("dialog.modal summary[aria-disabled=true]").click
    assert_no_selector "dialog.modal details[open]"
    find("dialog.modal summary[aria-disabled=true]").send_keys(:enter)
    assert_no_selector "dialog.modal details[open]"
    assert_selector "dialog.modal #hackatime-projects-hint a", text: "Connect Hackatime in Settings"
  end

  test "pressing the switched-off Hackatime box answers: the reason lights up and its button takes focus" do
    click_link "Add a project"
    find("dialog.modal summary[aria-disabled=true]").click
    assert_selector "dialog.modal #hackatime-projects-hint.multi__reason--nudge"
    assert_selector "dialog.modal #hackatime-projects-hint a:focus"
    assert_no_selector "dialog.modal details[open]"
  end

  test "the Connect Hackatime button carries the typed name to Settings, which offers the way back to the form with it" do
    click_link "Add a project"
    fill_in "Project name (required)", with: "Robot Pals"
    click_link "Connect Hackatime in Settings"
    assert_current_path(/\A\/settings/)
    click_link "Back to adding your project"
    assert_field "Project name (required)", with: "Robot Pals"
  end

  test "on a phone the Add project and Cancel buttons are part of the form, not stuck over it" do
    page.driver.browser.manage.window.resize_to(390, 800)
    click_link "Add a project"
    assert_selector "dialog.modal[open] .projects-actions" # waits for the form to load into the dialog
    assert_equal "static", page.evaluate_script("getComputedStyle(document.querySelector('dialog.modal .projects-actions')).position")
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "a click on the backdrop closes it" do
    click_link "Add a project"
    assert_selector "dialog.modal[open]"
    page.execute_script("const d = document.querySelector('dialog.modal'); d.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); d.dispatchEvent(new MouseEvent('click', { bubbles: true }))")
    assert_no_selector "dialog.modal[open]"
  end

  test "a blank name is explained inside the dialog, and a good one creates the project and lands on the dashboard" do
    click_link "Add a project"
    fill_in "Project name", with: "   "
    click_button "Add project"
    assert_selector "dialog.modal[open] [role=alert]", text: "Name"
    assert_equal 0, @user.projects.count

    fill_in "Project name", with: "Space Farm"
    click_button "Add project"
    assert_no_selector "dialog.modal[open]"
    assert_current_path dashboard_path
    assert_text "Space Farm added"
    assert_equal [ "Space Farm" ], @user.projects.reload.pluck(:name)
  end

  test "there is one Add project button: with no Hackatime project ticked it still creates the project and asks to link one" do
    click_link "Add a project"
    assert_selector "dialog.modal[open] button", text: "Add project", count: 1
    assert_no_text "link one later"
    fill_in "Project name", with: "Moon Base"
    click_button "Add project"
    assert_no_selector "dialog.modal[open]"
    assert_text "Moon Base added. Link a Hackatime project so your coding time counts."
    assert_equal [ [ "Moon Base", 0 ] ], @user.projects.reload.map { |project| [ project.name, project.hackatime_links.count ] }
  end

  test "an empty name shows the app's own box, the same as a spaces-only one" do
    click_link "Add a project"
    click_button "Add project"
    assert_selector "dialog.modal[open] [role=alert]", text: "One thing to fix"
    assert_selector "dialog.modal[open] [role=alert]", text: "Name can't be blank"
    assert_equal 0, @user.projects.count
  end

  test "Escape on a form with something typed asks first, and keeping it leaves the form as it was" do
    click_link "Add a project"
    fill_in "Project name", with: "Robot Garden"
    # A native confirm() inside a key event blocks the driver's own key press, so the answer is given by a stand-in that also records the question.
    page.execute_script("window.confirmAnswer = false; window.confirmAsked = []; window.confirm = (message) => { window.confirmAsked.push(message); return window.confirmAnswer }")
    page.send_keys(:escape)
    assert_equal [ "Close this and lose what you typed?" ], page.evaluate_script("window.confirmAsked")
    assert_selector "dialog.modal[open]"
    assert_field "Project name", with: "Robot Garden"
    page.execute_script("window.confirmAnswer = true")
    page.send_keys(:escape)
    assert_no_selector "dialog.modal[open]"
  end

  test "the stale error goes as soon as the name is typed" do
    click_link "Add a project"
    fill_in "Project name", with: "   "
    click_button "Add project"
    assert_selector "dialog.modal[open] [role=alert]", text: "Name can't be blank"
    assert_selector "input[name='project[name]'][aria-invalid=true]"
    fill_in "Project name", with: "Space Farm"
    assert_no_selector "dialog.modal [role=alert]"
    assert_no_selector "input[name='project[name]'][aria-invalid]"
  end

  test "opening the modal again clears the old added banner, and the dashboard names the active project" do
    click_link "Add a project"
    fill_in "Project name", with: "Space Slug"
    click_button "Add project"
    assert_text "Space Slug added"
    assert_selector ".stage__project-name", text: "Space Slug"
    within(".stage__project") { click_link "Add a project" }
    assert_selector "dialog.modal[open] h2#modal-title", text: "Add a project"
    assert_no_selector ".flash", visible: :all
  end
end
