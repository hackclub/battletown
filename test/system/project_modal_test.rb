require "application_system_test_case"

# "Add a project" in a real browser: one click makes the project, no dialog. (Request tests cover the markup: test/integration/project_modal_test.rb.)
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

  test "the add button makes a nameless project at once, with no dialog, and the dashboard calls it Your project" do
    click_button "Add a project"
    assert_text "Your project was added"
    assert_selector ".stage__project-name", text: "Your project"
    assert_no_selector "dialog.modal[open]"
  end

  test "with no Hackatime project to pick, the first step is the guide, not a dialog" do
    assert_selector "h2#stage-title", text: "Follow a guide or start coding.", visible: :all
    assert_selector "a.stage__cta", text: "Follow a guide"
    assert_no_selector "dialog.modal[open]"
  end
end
