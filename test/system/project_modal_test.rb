require "application_system_test_case"

# The dashboard's first step in a real browser: no dialog and no Add a project button. (Request tests cover the markup: test/integration/project_modal_test.rb.)
class ProjectModalSystemTest < ApplicationSystemTestCase
  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.projects.destroy_all
    # The free sticker is only offered after 15 counted coded minutes (Shop::StickerUnlock): this player has them (the fixture signed up in January).
    HourEntry.create!(user: @user, local_date: Hours::Days.today(@user), seconds: 15 * 60, source: "manual", note: "sticker unlock", idempotency_key: "system-sticker-unlock")
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit root_path
    @storage_at_start = page.evaluate_script("JSON.stringify(Object.entries(window.sessionStorage))") # for the failure message below
    page.execute_script("window.sessionStorage.clear()") # an earlier test may have put the sticker offer away (it is remembered per browser session)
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
    assert_selector ".stage__start", text: "Connect Hackatime"
    assert_no_button "Add a project"
    assert_no_selector "dialog.modal:not(.modal--sticker)[open]", visible: :all, wait: 1 # the free sticker's offer is the one pop-up the page opens
  end

  # What the page looks like when the pop-up is missing, for the failure message (CI is the only place these tests run).
  def sticker_state
    page.evaluate_script(<<~JS)
      JSON.stringify({ storage: Object.entries(window.sessionStorage), url: location.pathname,
                       dialogs: Array.from(document.querySelectorAll("dialog")).map((dialog) => [dialog.className, dialog.open, dialog.isConnected]) })
    JS
  end

  test "the free sticker is offered in a pop-up that opens by itself, and Not now puts it away" do
    assert page.has_selector?("dialog.modal--sticker[open]", text: /claim your free sticker/i), # the tag lowercases its heading, and a browser reports the text as shown
            "no sticker pop-up open: #{sticker_state}, session storage when the test began: #{@storage_at_start}"
    assert_selector "dialog.modal--sticker a[href='#{new_shop_sticker_path}']", text: "Claim it"
    click_button "Not now"
    assert_no_selector "dialog.modal--sticker[open]"
  end
end
