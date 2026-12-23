require "application_system_test_case"
require_relative "../support/hackatime_helper"

# The dashboard's long Hackatime project list in a real browser: fold, filter, and a ticked row that stays in the form.
class ProjectListSystemTest < ApplicationSystemTestCase
  include HackatimeHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.projects.destroy_all
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => (1..30).map { |n| { "name" => format("proj-%02d", n), "total_seconds" => 100, "most_recent_heartbeat" => (Time.utc(2026, 11, 1) + n.hours).iso8601 } } } ] }
    connect_hackatime(@user)
    sign_in
  end

  teardown do
    # "Not now" is remembered for the browser session: leave the sticker offer as other tests expect it.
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

  def sign_in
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
    # The free sticker offer opens by itself (unless an earlier test in this browser put it away) and would cover the list.
    click_button "Not now" if page.has_selector?("dialog#sticker-offer-dialog[open]", wait: 1)
    assert_no_selector "dialog#sticker-offer-dialog[open]"
  end

  # How many project rows are on offer: not filtered out and not in a fold that is shut. (Counted in the page, not with Capybara's visibility: the list
  # scrolls inside the band, and a row scrolled out of view is still a row.)
  def assert_rows(count)
    page.document.synchronize do
      shown = page.evaluate_script("[...document.querySelectorAll('.stage__link label.multi__option')].filter((row) => !row.hidden && !row.closest('details:not([open])')).length")
      raise Capybara::ExpectationNotMet, "expected #{count} project rows, found #{shown}" unless shown == count
    end
  end

  test "five rows, Show 25 more opens the rest, the filter narrows it, and a ticked row still submits" do
    assert_rows 5
    assert_selector ".stage__link .multi__name", text: "proj-30", match: :first
    # The filter is at the top while the list is still folded, and it reaches the folded rows too.
    assert page.evaluate_script("document.querySelector('#hackatime-inline-filter').compareDocumentPosition(document.querySelector('.multi__option')) & Node.DOCUMENT_POSITION_FOLLOWING")
    slot_top = "document.querySelector('.stage__next').getBoundingClientRect().top + window.scrollY"
    top_folded = page.evaluate_script(slot_top)
    find(".multi__more-toggle", text: "Show 25 more").click
    assert_in_delta top_folded, page.evaluate_script(slot_top), 1, "opening the list must not move the ground: the sky and ground keep their height"
    # The card is never cut off: the band does not scroll inside itself, the list is the one scroll box, and the card sits whole inside the band.
    assert page.evaluate_script("(() => { const band = document.querySelector('.stage__next'); return band.scrollHeight <= band.clientHeight })()"), "the band holds its card whole instead of scrolling it"
    assert page.evaluate_script("(() => { const list = document.querySelector('.stage__link .multi__options'); return list.scrollHeight > list.clientHeight })()"), "a long list scrolls in its own box"
    assert page.evaluate_script("(() => { const card = document.querySelector('.stage__link').getBoundingClientRect(); const band = document.querySelector('.stage__next').getBoundingClientRect(); return card.top >= band.top && card.bottom <= band.bottom })()"), "the card sits whole inside the band"
    assert_rows 30
    # Open: "Show fewer" is below the last project, and the "Show 25 more" row is gone.
    assert_no_selector "summary.multi__more-toggle", visible: :visible
    assert page.evaluate_script("document.querySelector('.multi__less').compareDocumentPosition(document.querySelector('.multi__more-list')) & Node.DOCUMENT_POSITION_PRECEDING")
    fill_in "Filter your Hackatime projects", with: "proj-07"
    assert_rows 1
    check "proj-07"
    fill_in "Filter your Hackatime projects", with: "nothing-like-this"
    assert_text "No project matches."
    fill_in "Filter your Hackatime projects", with: ""
    assert_rows 30
    assert_checked_field "proj-07"
    click_button "Show fewer"
    assert_rows 5
    find(".multi__more-toggle", text: "Show 25 more").click
    fill_in "Filter your Hackatime projects", with: "proj-30" # a row from the first five
    assert_rows 1
  end
end
