require "application_system_test_case"
require_relative "../support/hackatime_helper"

# The project name at the top of the dashboard band is a menu: "Edit this project" opens the project's edit page, where the Hackatime row's picker changes the links and saves on its own.
class DashboardEditProjectSystemTest < ApplicationSystemTestCase
  include HackatimeHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.projects.destroy_all
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => %w[alpha beta].map { |n| { "name" => n, "total_seconds" => 100, "most_recent_heartbeat" => Time.utc(2026, 11, 1).iso8601 } } } ] }
    connect_hackatime(@user)
    @project = Projects::Create.call(user: @user, attributes: { name: "Space Farm" }, hackatime_names: [ "alpha" ]).project
  end

  teardown do
    begin
      visit root_path
      page.execute_script("window.sessionStorage.clear()")
    rescue Selenium::WebDriver::Error::WebDriverError
      nil
    end
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    stop_fake_hackatime
  end

  test "The project name menu on the dashboard opens the edit page, and saving the Hackatime row changes the linked projects" do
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
    click_button "Not now" if page.has_selector?("dialog#sticker-offer-dialog[open]", wait: 1)
    assert_no_selector "dialog#sticker-offer-dialog[open]"

    find("summary.stage__edit", text: "Space Farm").click
    click_link "Edit this project"
    assert_current_path edit_project_path(@project, from: "dashboard")
    find("#field_hackatime a.edit-row__button").click
    assert_field "alpha", checked: true
    check "beta"
    within("#field_hackatime") { click_button "Save" }

    assert_selector "#field_hackatime .settings-saved", text: "Saved"
    assert_equal %w[alpha beta], @project.reload.hackatime_links.pluck(:hackatime_project).sort
  end

  test "The project name menu on the dashboard switches the active project and the band shows the new name" do
    other = Projects::Create.call(user: @user, attributes: { name: "Pixel Dungeon" }, hackatime_names: [ "beta" ]).project
    @project.make_active!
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
    click_button "Not now" if page.has_selector?("dialog.modal--sticker[open]", wait: 1)
    assert_no_selector "dialog.modal--sticker[open]"

    find("summary.stage__edit", text: "Space Farm").click
    within(".project-switch") { click_button "Pixel Dungeon" }
    assert_current_path dashboard_path
    assert_selector "summary.stage__edit", text: "Pixel Dungeon"
    assert other.reload.active?
  end
end
