require "application_system_test_case"

# The dashboard's first step in a real browser: no dialog and no Add a project button. (Request tests cover the markup: test/integration/project_modal_test.rb.)
class ProjectModalSystemTest < ApplicationSystemTestCase
  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.projects.destroy_all
    @user.update_columns(created_at: Time.zone.parse(Shop::StickerUnlock.config.fetch(:unlock_from)) + 1.day) # a new player: the sticker waits for 15 minutes of coding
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

  test "under 15 minutes of coding the sticker is only a small goal line, with no pop-up" do
    assert_selector ".stage__sticker-goal", text: "15 minutes of coding unlocks a free sticker."
    assert_no_selector "dialog.modal--sticker[open]", visible: :all
  end

  test "at 15 minutes the free sticker is offered in a pop-up that opens by itself, and Not now puts it away" do
    @user.update_columns(signed_up_on: Date.current - 30)
    @user.projects.create!(name: "Space Farm", kind: "game").hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm", link_method: "manual")
    HourEntry.create!(user: @user, local_date: Hours::Days.today(@user), seconds: 900, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8))
    visit dashboard_path
    assert page.has_selector?("dialog.modal--sticker[open]", text: "Claim your free sticker"), "no sticker pop-up open: #{sticker_state}, session storage when the test began: #{@storage_at_start}"
    assert_selector "dialog.modal--sticker form#shop-redeem-sticker button", text: "Claim it"
    click_button "Not now"
    assert_no_selector "dialog.modal--sticker[open]"
  end
end
