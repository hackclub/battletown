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
    assert_equal "project_name", page.evaluate_script("document.activeElement.id")
    page.send_keys(:escape)
    assert_no_selector "dialog.modal[open]"
    assert_selector "dialog.modal turbo-frame#new_project .modal__loading", visible: :all, text: "Loading", wait: 1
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
end
