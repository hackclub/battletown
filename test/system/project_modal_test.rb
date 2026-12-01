require "application_system_test_case"

# The dashboard's first step in a real browser: no dialog and no Add a project button. (Request tests cover the markup: test/integration/project_modal_test.rb.)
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

  test "with no Hackatime project to pick, the first step is a line about coding: no dialog, no Add a project button" do
    assert_selector "h2#stage-title", text: "Follow a guide or start coding.", visible: :all
    assert_selector ".stage__start", text: "Start coding with Hackatime running"
    assert_no_button "Add a project"
    assert_no_selector "dialog.modal:not(.modal--sticker)[open]", visible: :all, wait: 1 # the free sticker's offer is the one pop-up the page opens
  end

  test "the free sticker is offered in a pop-up that opens by itself, and Not now puts it away" do
    assert_selector "dialog.modal--sticker[open]", text: "Claim your free sticker"
    assert_selector "dialog.modal--sticker a[href='#{new_shop_sticker_path}']", text: "Claim your free sticker"
    click_button "Not now"
    assert_no_selector "dialog.modal--sticker[open]"
  end
end
