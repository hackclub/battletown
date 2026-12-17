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

  # The pop-up from the project menu (the one place to link Hackatime projects): one tap on the menu item opens it, and with two projects a select
  # at its top switches which one is being linked, in the same dialog.
  test "the project menu opens the Link Hackatime projects pop-up, and its select switches the project in place" do
    @user.projects.destroy_all
    first = Project.create!(user: @user, name: "Space Farm", kind: "game")
    second = Project.create!(user: @user, name: "Pixel Dungeon", kind: "game")
    first.make_active!
    visit dashboard_path
    click_button "Not now" if page.has_selector?("dialog.modal--sticker[open]", wait: 1)
    find("summary.stage__edit", text: "Space Farm").click
    click_link "Link Hackatime projects"
    within "dialog[aria-labelledby=modal-title][open]" do
      assert_selector "h2", text: "Link Hackatime projects"
      assert_selector "#link-project-select option[selected]", text: "Space Farm", visible: :all
      select "Pixel Dungeon", from: "link-project-select"
      assert_selector "form[action='#{link_project_path(second)}']"
    end
    send_keys :escape
    assert_no_selector "dialog[aria-labelledby=modal-title][open]"
  end

  test "?hackatime=1 opens the pop-up on load, and /projects/link lands there" do
    @user.projects.destroy_all
    Project.create!(user: @user, name: "Space Farm", kind: "game").make_active!
    visit dashboard_path(hackatime: 1)
    click_button "Not now" if page.has_selector?("dialog.modal--sticker[open]", wait: 1)
    assert_selector "dialog[aria-labelledby=modal-title][open] h2", text: "Link Hackatime projects"
    assert_no_selector "#link-project-select"
    visit link_projects_path
    assert_current_path dashboard_path(hackatime: 1)
  end

  # The whole path from the keyboard: the project menu opens on Enter with focus on its first row, the arrows reach every row (the checked one too, then the three
  # actions, wrapping round), Enter on "Link Hackatime projects" opens the pop-up, Tab walks it in the order it reads, and Escape closes it with focus back on the
  # project-name button.
  test "the Link Hackatime projects path works from the keyboard alone" do
    @user.projects.destroy_all
    first = Project.create!(user: @user, name: "Space Farm", kind: "game")
    second = Project.create!(user: @user, name: "Pixel Dungeon", kind: "game")
    first.make_active!
    second.link_suggestions.create!(hackatime_project: "proj-05")
    visit dashboard_path
    click_button "Not now" if page.has_selector?("dialog.modal--sticker[open]", wait: 1)
    focused = -> { page.evaluate_script("(() => { const e = document.activeElement; return (e.textContent || '').trim().replace(/\\s+/g, ' ') || e.id || e.tagName })()") }

    find("summary.stage__edit", text: "Space Farm").send_keys(:enter)
    assert_selector ".project-switch[open]"
    page.document.synchronize { raise Capybara::ExpectationNotMet, "focus is on #{focused.call.inspect}" unless focused.call == "Space Farm" } # Enter opens the menu with focus on its first row, the checked project
    seen = [ focused.call ]
    4.times { page.send_keys(:down); seen << focused.call }
    assert_equal [ "Space Farm", "Pixel Dungeon", "Link Hackatime projects", "Add a project", "Edit this project" ], seen
    page.send_keys(:down)
    assert_equal "Space Farm", focused.call, "the arrows wrap round"
    2.times { page.send_keys(:down) }
    assert_equal "Link Hackatime projects", focused.call
    page.send_keys(:enter)

    assert_selector "dialog[aria-labelledby=modal-title][open] h2", text: "Link Hackatime projects"
    assert_selector "dialog[aria-labelledby=modal-title][open] #link-project-select"
    visited = []
    80.times do
      page.send_keys(:tab)
      visited << page.evaluate_script("(() => { const e = document.activeElement; return e.closest('dialog') ? (e.id || e.textContent.trim() || e.className) : 'outside' })()")
      break if visited.last == "Cancel"
    end
    order = [ "Yes, link it", "No thanks", "link-project-select", "Choose projects" ]
    order.each_cons(2) { |a, b| assert_operator visited.index(a), :<, visited.index(b), "#{a} comes before #{b} in #{visited.inspect}" }
    save = visited.index("Link it") || visited.index("Save") # "Link it" until a project is linked
    assert save, visited.last(5).inspect
    assert_operator visited.index("Choose projects"), :<, save, visited.inspect
    assert_operator save, :<, visited.index("Cancel"), visited.inspect
    assert_not_includes visited, "outside", "focus stays in the pop-up"

    page.send_keys(:escape)
    assert_no_selector "dialog[aria-labelledby=modal-title][open]"
    assert page.evaluate_script("document.activeElement.classList.contains('project-switch__button')"), "focus is back on the project-name button"
  end
end
