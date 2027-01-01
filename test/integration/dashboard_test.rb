require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/bosses_helper"
require_relative "../support/ship_images_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"

class DashboardTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include BossesHelper
  include ShipImagesHelper
  include ShipsTestSupport
  include HackatimeHelper

  # The most SQL statements one dashboard render may run for a typical user (everything on the page at once). The page
  # runs about eighteen; the headroom is for small additions, not for an N+1.
  QUERY_BOUND = 35 # 30, plus the two queries of the band's project name menu (every player has it now), plus the one query for the one-time Crescent import card (YswsImport::Offer), the typical wait on a waiting ship (cached in production) and the commit step's one (the last "I've committed" press)

  # Another user's coin balance, in the two ways the page could write it. Large on purpose: the page is full of record ids (/projects/777/link),
  # and a small balance is sometimes one of them.
  OTHER_COINS = 7_654_321
  OTHER_COINS_SHOWN = [ "7654321", "7,654,321" ].freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30) # days before the account existed do not count
    # These tests are about the page without commit marks (a game with no GitHub app); the commit step has its own tests (CommitMarksTest).
    @github_client_id = Rails.configuration.x.github.client_id
    Rails.configuration.x.github.client_id = nil
  end

  teardown do
    Rails.configuration.x.github.client_id = @github_client_id
    stop_fake_hackatime # several tests start a fake Hackatime: it must never outlive them (HackatimeHelper#after_teardown checks)
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def dashboard
    sign_in_as @user
    get dashboard_path
    assert_response :success
  end

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  # Gives the user everything the page can show: a streak, a boss, coins, a project with a ship, Hackatime, a prize.
  def fill_in_everything(user)
    (1..3).each { |back| add_hours(user, @today - back, 1500) }
    add_hours(user, @today, 1000)
    make_boss(hp: 100, hp_per_hour_milli: 1_000) unless Boss.live.exists?
    give_coins(user, 30)
    project = make_project(user)
    code(user, @today - 1, 3600)
    submit_ship(project)
    connect_hackatime(user)
    user.update_columns(prize_key: "tshirt")
  end

  # --- access ---

  test "signed-out visitors are sent home and the not-onboarded to onboarding" do
    get dashboard_path
    assert_redirected_to root_path
    sign_in_as users(:new_user)
    get dashboard_path
    assert_redirected_to onboarding_path
  end

  # --- what the page is: the whiteboard sketch and nothing else ---

  test "the page is the stage and nothing else: one hidden h1, the stage, no footer, none of the old cards" do
    Flipper.enable(:earning_boosts)
    fill_in_everything(@user)
    dashboard
    assert_select "h1.visually-hidden", count: 1, text: "Dashboard"
    assert_equal [ "stage" ], css_select("main .dashboard > section").map { |node| node["class"].to_s.split.first }
    assert_equal [ "h1", "section", "dialog", "dialog" ], css_select("main .dashboard > *").map(&:name), "the prize's pop-up and the streak pop-up are the only things beside the stage"
    assert_select "footer", 0
    %w[dash-today dash-project dash-coins dash-hackatime dash-prize dash-team dash-streak dash-returning dash-firstrun boss-card].each do |old|
      assert_select ".#{old}", 0, "the old #{old} section is gone"
    end
    assert_no_match(/Welcome, /, response.body)
    assert_no_match(/coming soon/i, response.body)
  end

  test "the stage's parts are in reading order: the gear, boss health, the coin tag and prize, the boss, then the one next step" do
    fill_in_everything(@user)
    dashboard
    parts = css_select(".stage > *").map { |node| node["class"].to_s.split.first }
    assert_equal %w[stage__gear stage__top stage__prize-area stage__arena stage__next], parts.first(5)
    assert_select "section.stage.on-map[aria-labelledby='stage-title'] h2#stage-title", 1
    assert_select ".stage > .stage__prize-area div.stage__coins"
    assert_select ".stage__arena > a.stage__prize[href='#{shop_path}'][data-action='shop-item#open']"
    assert_select ".stage__prize-area #dash-goal", 0, "the progress bar moved down to where the button would be"
    assert_select ".meter.meter--boss progress#stage-boss-health", 1
  end
  test "every native progress element has a label and a text value" do
    fill_in_everything(@user)
    dashboard
    css_select("progress").each do |bar|
      assert css_select("label[for='#{bar["id"]}']").any?, "progress ##{bar["id"]} has no label"
      assert_not bar.text.strip.empty?, "progress ##{bar["id"]} has no fallback text"
      assert bar["aria-describedby"].present?, "progress ##{bar["id"]} has nothing describing it"
    end
  end

  test "no inline styles, no inline scripts and every id is unique" do
    fill_in_everything(@user)
    dashboard
    assert_select "[style]", 0
    assert_select "main script", 0
    ids = css_select("main [id]").map { |node| node["id"] }
    assert_equal ids.uniq.size, ids.size
  end

  test "the Hack Club name is written correctly everywhere" do
    fill_in_everything(@user)
    dashboard
    assert_no_match(/Hackclub|HackClub|\bhack club\b/, response.body)
  end

  # --- the goal card ---

  test "the goal bar runs to the goal; once the goal is met the bar gives way to the next step" do
    make_project(@user)
    connect_hackatime(@user) # the bar shows only while Hackatime is connected
    @user.update_columns(pace_minutes: 120)
    add_hours(@user, @today, 30 * 60)
    dashboard
    assert_select "progress#dash-today-progress[max='7200'][value='1800']"
    assert_select ".goal-tick", 1, "one mark, at the bar's end"
    assert_select "#dash-goal h2.visually-hidden", "Daily goal"
    add_hours(@user, @today, 420 * 60)
    get dashboard_path
    assert_select "#dash-goal", 0
    assert_select "h2#stage-title", "Done for the day."
    assert_select ".stage__next .next-step__note", "Done for the day."
    assert_select ".stage__cta", 0, "no button prompts anything"
  end
  test "the goal bar shows when the next streak day opens inside the 2-hour gap, and nothing once the day counted" do
    make_project(@user)
    connect_hackatime(@user)
    zone = Hours::Days.zone(@user.time_zone)
    midnight = @today.in_time_zone(zone)
    add_hours(@user, @today - 1, 900)
    add_hours(@user, @today, 1200)
    DayMark.create!(user: @user, local_date: @today - 1, reached_at: midnight - 15.minutes, source: "heartbeats")
    today_mark = DayMark.create!(user: @user, local_date: @today, reached_at: nil, source: "heartbeats")
    travel_to midnight + 20.minutes do
      dashboard
      assert_select "#dash-goal #dash-streak-line.goal-card__text", "Next streak day opens at 1:45am"
    end
    today_mark.update!(reached_at: midnight + 6.hours)
    travel_to midnight + 7.hours do
      dashboard
      assert_select "#dash-streak-line", 0
    end
  end
  test "the goal bar has one tick, at the bar's end, whatever the goal; there are no commit ticks" do
    make_project(@user)
    connect_hackatime(@user) # the bar shows only while Hackatime is connected
    @user.update_columns(pace_minutes: 240)
    add_hours(@user, @today, 90 * 60)
    dashboard
    assert_select ".goal-tick", 1
    assert_select ".goal-tick--goal .goal-tick__full", "goal"
    assert_select ".goal-tick--goal[data-goal-mark-percent-value='100.0']", 1
    assert_select ".goal-tick.is-done", 0, "90 minutes is short of a 4 hour goal"
    assert_select "[class*='goal-tick--commit']", 0
  end
  test "a goal of an hour or less has the same one tick" do
    make_project(@user)
    connect_hackatime(@user) # the bar shows only while Hackatime is connected
    @user.update_columns(pace_minutes: 30)
    dashboard
    assert_select ".goal-tick", 1
    assert_select ".goal-tick--goal .goal-tick__full", "goal"
    assert_select ".goal-tick.is-done", 0
  end
  test "the daily goal bar stands in the next-step slot once a project is linked" do
    dashboard
    assert_select "#dash-goal", 0, "nothing linked yet: the slot holds the next step, not the bar"
    assert_no_match(/What are you working on today/, response.body)
    make_project(@user)
    connect_hackatime(@user)
    get dashboard_path
    assert_no_match(/What are you working on today/, response.body)
    assert_select "button.stage__toggle, [data-controller='dash-view'], [data-dash-view-target]", 0
    assert_select ".stage__goal #dash-today-progress", 1
  end
  test "the health bar is a health bar: the bar, with the boss's name and what is left written on it" do
    make_boss(name: "Grimlord")
    dashboard
    assert_select ".stage__health progress#stage-boss-health", 1
    assert_select ".stage__plates[aria-hidden='true'] .stage__plate--name", "Grimlord"
    assert_select ".stage__plates .stage__plate", 2
    assert_equal 1, css_select("label[for='stage-boss-health']").size, "the bar is named once for assistive tech"
  end

  # --- the stage's next step ---

  test "short of the goal the stage says the time until it (for assistive tech) and shows no Ship button and no time text" do
    make_project(@user)
    connect_hackatime(@user) # the bar shows only while Hackatime is connected
    make_boss
    add_hours(@user, @today, 600)
    dashboard
    assert_select "h2#stage-title", "About 50 minutes until you reach today's goal."
    assert_select "h2#stage-title.visually-hidden", 1, "the sentence is for screen readers: nobody else sees it"
    assert_select ".stage__progress, .stage__headline, .stage__hint", 0, "no headline under the boss"
    assert_select ".stage__cta", 0, "no Ship button while hours are short"
    assert_select ".stage__next #dash-goal", 1, "the progress bar stands where the button would"
    assert_select "#stage-reason", 0
  end
  test "a project with some time but not enough shows nothing about it in the next-step spot" do
    make_project(@user)
    connect_hackatime(@user) # the bar shows only while Hackatime is connected
    code(@user, @today - 1, 1800)
    dashboard
    assert_select "#stage-reason", 0
    assert_select ".stage__cta", 0
    assert_no_match(/minutes of coding to go\./, css_select(".stage__next").text)
  end
  test "the dev add-time buttons are not on the page outside development" do
    make_project(@user)
    dashboard
    assert_select ".stage__dev", 0
  end

  test "past the goal with something to ship the button is a link, with no minimum on its length" do
    project = make_project(@user)
    connect_hackatime(@user)
    add_hours(@user, @today, 3700)
    dashboard
    assert_select "h2#stage-title", "Done for the day."
    assert_select ".stage a.stage__cta", 0
    code(@user, @today - 1, 600)
    get dashboard_path
    assert_select "h2#stage-title", "You have enough coding time to ship Space Farm."
    assert_select ".stage a.stage__cta[href='#{new_project_ship_path(project)}']", "Ship 10 minutes on Space Farm"
    assert_select "#stage-reason", 0
    assert_select "#dash-goal", 0, "the progress bar gives way to the Ship button"
  end

  test "below the goal there is no Ship button on the dashboard, however long the window" do
    make_project(@user)
    connect_hackatime(@user)
    @user.update_columns(pace_minutes: 240)
    code(@user, @today - 1, 3 * 3600)
    add_hours(@user, @today, 10 * 60)
    dashboard
    assert_select ".stage a.stage__cta", 0
    assert_select "#dash-goal", 1
  end

  # The ship prompts for a project's first ship (no earlier ship): nothing until an hour before its own fall (10h to 11h), then the loud alert, and
  # what an hour earns inside the fall. The normal-ship wording is in test/services/ships/deflation_notice_test.rb.
  def deflation_dashboard(seconds)
    make_project(@user)
    connect_hackatime(@user)
    days = seconds.divmod(4 * 3600)
    days[0].times { |n| code(@user, @today - 1 - n, 4 * 3600) }
    code(@user, @today - 1 - days[0], days[1]) if days[1].positive?
    get dashboard_path
    assert_response :success
  end

  test "a first ship under 9 unshipped hours says nothing about the rate, at 4 hours or at 5" do
    sign_in_as @user
    deflation_dashboard(5 * 3600)
    assert_select "#dash-deflation-line", 0
    assert_select "#dash-ship-warning", 0
  end

  test "a first ship's warning box starts at 9 hours and says how long is left" do
    sign_in_as @user
    deflation_dashboard(9 * 3600)
    assert_select ".stage__next p#dash-ship-warning.alert[data-variant=warning]", "Ship now, within 1h more coding to keep the full 10 coins an hour. Hours past 10h earn less."
  end

  test "a first ship at exactly 10 hours shows the Ship now alert in the site's warning style" do
    sign_in_as @user
    deflation_dashboard(10 * 3600)
    assert_select ".stage__next p#dash-ship-warning.alert[data-variant=warning]", "Ship now! You've coded 10h on this project. Each extra hour earns fewer coins, down to 8 an hour."
  end

  test "a first ship in its fall says what an hour earns, alongside the alert" do
    sign_in_as @user
    deflation_dashboard(10 * 3600 + 1800)
    assert_select "#dash-ship-warning", /Ship now! You've coded 10h 30m on this project\. Each extra hour earns fewer coins, down to 8 an hour\./
    assert_select "#dash-deflation-line", "You're earning about 9 coins an hour now, easing to 8 by 11h."
  end

  test "the Slack invite is an item in the gear menu until their account is linked to Slack, and no longer a card in the band" do
    @user.update!(slack_id: nil)
    dashboard
    assert_select ".stage__gear .account-menu__items a.account-menu__item[href='https://slack.hackclub.com'][target=_blank]", "Join Hack Club's Slack"
    assert_select "aside.stage__toast, .stage__notice", 0
    @user.update!(slack_id: "U123TEST")
    get dashboard_path
    assert_select ".account-menu__item[href='https://slack.hackclub.com']", 0
  end

  test "connected to Hackatime but nothing seen yet: a plain line says it is linked and to start coding, and the page rechecks by itself" do
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => [] } ] }
    connect_hackatime(@user)
    dashboard
    assert_select ".stage__start[data-controller='hackatime-watch']"
    assert_select ".stage__start .next-step__note", "Hackatime is linked. Start coding to connect your projects."
    assert_select ".stage__start a", 0, "no button or link: just the status line"
    assert_no_match(/Set up Hackatime in your editor/, response.body)
    assert_no_match(/check on our own/, response.body)
    assert_select ".stage__next[data-step='guide-code']"
    assert_select ".stage__start a[href='#{dashboard_path}']", 0, "no Check now link: the page rechecks by itself"
    assert_select ".stage__next #dash-goal", 0, "no progress bar until Hackatime has seen something"
    assert_select ".stage__start form[action='/auth/hackatime']", 0
  end

  test "the next step follows the project: start coding, pick from Hackatime right there, view a ship" do
    dashboard
    assert_select "h2#stage-title", "Follow a guide or start coding."
    assert_select ".stage__start .next-step form[action='/auth/hackatime'] button.btn[data-variant=row].next-step__row .next-step__label", "Connect Hackatime"
    assert_select ".stage__next #dash-goal", 0, "no progress bar until Hackatime is connected"
    assert_select ".stage__start a[href='https://hackatime.hackclub.com/setup']", 0, "not connected yet: connecting comes before setting up an editor"
    assert_no_match(/Add a project|Your projects|Add details|bonus|Just starting/, css_select(".stage").text)

    project = make_project(@user, name: "", hackatime: nil)
    get dashboard_path
    assert_select ".stage__start"
    assert_select ".stage__project-name", 0

    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => [ { "name" => "space-farm", "total_seconds" => 60 }, { "name" => "second", "total_seconds" => 60 } ] } ] }
    connect_hackatime(@user)
    get dashboard_path
    assert_select "h2#stage-title", "Link your Hackatime project to count toward a ship."
    assert_select "form[action='#{link_project_path(project)}'] input[value='space-farm']"
    assert_select ".stage__link .next-step__title", "Pick your project"
    assert_select ".stage__link .multi--inline label.multi__option input[type=checkbox][name='hackatime_link[hackatime_projects][]']", 2
    assert_select ".stage__link details, .stage__link summary, .stage__link .multi__label, .stage__link .field__hint", 0, "an open list, with no dropdown, label or hint"
    assert_no_match(/Choose projects|Hackatime projects|before you joined/, css_select(".stage__link").text)
    project.destroy
    get dashboard_path
    assert_select "form[action='#{link_projects_path}'] input[value='space-farm']"
    project = make_project(@user, hackatime: nil)

    project.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm", link_method: "manual")
    code(@user, @today - 3, 3600)
    ship = submit_ship(project)
    get dashboard_path
    assert_select ".stage a.stage__cta[href='#{ship_path(ship)}']", 0, "a ship waiting for review never takes the step"
  end

  # --- a ship sent back for changes ---

  test "a ship sent back for changes comes first: it beats the commit and ship steps, with the reviewer's to-dos and a link to fix and ship again" do
    project = make_project(@user)
    code(@user, @today - 3, 3600)
    ship = submit_ship(project)
    Ships::RequestChanges.call(ship: ship, reviewer: users(:new_user), todos: [ "The demo link does not open." ])
    connect_hackatime(@user)
    code(@user, @today - 1, 3600)
    add_hours(@user, @today, 3600)
    dashboard
    assert_select ".stage__next[data-step='fix']"
    assert_select ".stage a.stage__cta[href^='#{new_project_ship_path(project)}'] .next-step__label", "Your ship needs changes"
    assert_equal new_project_ship_path(project, from: ship.id), css_select(".stage a.stage__cta").first["href"]
    assert_select ".stage__next .changes-todos label", "The demo link does not open."
    assert_select ".stage__next .next-step__note", 0, "the to-dos are listed above, so the step does not repeat them"
    assert_select "h2#stage-title", "Your ship needs changes."
    assert_select ".stage__next #dash-goal", 0, "it stands in the progress bar's place"
  end

  test "a note that is not a to-do list is cut short under the step, and the Connect step still shows under it" do
    project = make_project(@user)
    code(@user, @today - 3, 3600)
    ship = submit_ship(project)
    Ships::RequestChanges.call(ship: ship, reviewer: users(:new_user), todos: [ "placeholder" ])
    ship.update_columns(review_todos: [], rejection_reason: ("The demo is broken and the README is empty. " * 6).strip)
    dashboard
    note = css_select(".stage__next .next-step__note").first.text
    assert_operator note.length, :<=, 140
    assert note.end_with?("…")
    labels = css_select(".stage__next .next-step__label").map { |label| label.text.strip }
    assert_equal [ "Your ship needs changes", "Connect Hackatime" ], labels
  end

  test "once the ship is sent again the fix step goes away" do
    project = make_project(@user)
    code(@user, @today - 3, 3600)
    Ships::RequestChanges.call(ship: submit_ship(project), reviewer: users(:new_user), todos: [ "Add a real README." ])
    connect_hackatime(@user)
    again = submit_ship(project)
    get_ok = dashboard
    assert_select ".stage__next[data-step='fix']", 0
    assert_select ".stage a.stage__cta[href='#{ship_path(again)}']", 0, "a ship waiting for review never takes the step"
  end

  # --- Hackatime not connected, with a project already linked ---

  CONNECT_FORM = ".stage__next .next-step form[action='/auth/hackatime'][method=post]".freeze

  test "a linked project without Hackatime connected still shows the Connect Hackatime step, in the progress bar's place" do
    make_project(@user) # linked to space-farm, but no HackatimeConnection
    code(@user, @today, 600)
    dashboard
    assert_select "#{CONNECT_FORM} button.btn[data-variant=row].next-step__row .next-step__label", "Connect Hackatime"
    assert_select ".stage__next .next-step__note", "It counts the time you spend coding."
    assert_select ".stage__next #dash-goal", 0, "no progress bar while nothing is syncing: it would look connected"
    assert_select ".stage__next [data-controller='hackatime-watch']", 0, "nothing to poll for: connecting reloads the dashboard"
  end

  test "a linked project whose Hackatime connection needs reconnecting shows Reconnect Hackatime" do
    make_project(@user)
    connect_hackatime(@user, needs_reconnect: true, last_error_code: "unauthorized")
    dashboard
    assert_select "#{CONNECT_FORM} .next-step__label", "Reconnect Hackatime"
    assert_select ".stage__next .next-step__note", "Your time isn't syncing right now."
    assert_select ".stage__next #dash-goal", 0
  end

  test "an expired token with no refresh token is a reconnect too; one that can be refreshed is still connected" do
    make_project(@user)
    connection = connect_hackatime(@user, expires_at: 1.hour.ago)
    dashboard
    assert_select "#{CONNECT_FORM} .next-step__label", "Reconnect Hackatime"

    connection.update!(refresh_token: HackatimeHelper::SECRET_REFRESH)
    get dashboard_path
    assert_select CONNECT_FORM, 0
    assert_select ".stage__next #dash-goal", 1
  end

  test "a connected player with a linked project never sees the Connect step, only the progress bar" do
    make_project(@user)
    connect_hackatime(@user)
    dashboard
    assert_select "form[action='/auth/hackatime']", 0
    assert_select ".stage__next #dash-goal", 1
  end

  test "a project that can ship keeps its Ship button and shows the Connect step under it while Hackatime is not connected" do
    project = make_project(@user)
    code(@user, @today - 1, 3600)
    code(@user, @today - 2, 3600)
    code(@user, @today, 3600) # the day's goal (an hour) is met: the ship waits for it
    dashboard
    assert_select ".stage a.stage__cta[href='#{new_project_ship_path(project)}']", "Ship 3 hours on Space Farm"
    assert_select "#{CONNECT_FORM} .next-step__label", "Connect Hackatime"
    labels = css_select(".stage__next .next-step__label").map { |label| label.text.strip }
    assert_equal [ "Ship 3 hours on Space Farm", "Connect Hackatime" ], labels, "the ship first, then connecting"

    connect_hackatime(@user)
    get dashboard_path
    assert_select "form[action='/auth/hackatime']", 0
  end

  test "with no project, a connection that needs reconnecting says Reconnect Hackatime" do
    connect_hackatime(@user, needs_reconnect: true)
    dashboard
    assert_select ".stage__start #{CONNECT_FORM.delete_prefix('.stage__next ')} .next-step__label", "Reconnect Hackatime"
  end

  test "a long Hackatime list shows the 5 with the most time, then Show N more, and a very long one gets a scrolling filtered rest" do
    make_project(@user, name: "", hackatime: nil)
    fake = start_fake_hackatime
    projects = (1..30).map { |n| { "name" => format("proj-%02d", n), "total_seconds" => n * 100 } }
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => projects.shuffle } ] }
    connect_hackatime(@user)
    dashboard
    boxes = css_select(".stage__link .multi--inline input[type=checkbox][name='hackatime_link[hackatime_projects][]']")
    assert_equal 30, boxes.size, "every project is a box in the form, shown or not"
    assert_equal %w[proj-30 proj-29 proj-28 proj-27 proj-26 proj-25], boxes.first(6).map { |box| box["value"] }, "most time first"
    assert_select ".stage__link fieldset > label.multi__option", 5
    assert_select ".stage__link details.multi__more:not([open]) > summary", text: /Show 25 more/
    assert_select ".stage__link details.multi__more label.multi__option", 25
    assert_select ".stage__link .multi__more-list--scroll", 1
    assert_select ".stage__link input[type=search][hidden][data-project-filter-target=filter]", 1, "the filter shows once JavaScript runs"
  end

  test "six Hackatime projects show all six, seven show five and Show 2 more, and the filter is there for any list over five" do
    make_project(@user, name: "", hackatime: nil)
    fake = start_fake_hackatime
    count = 6
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => (1..count).map { |n| { "name" => "p#{n}" } } } ] }
    connect_hackatime(@user)
    dashboard
    assert_select ".stage__link label.multi__option", 6
    assert_select ".stage__link details", 0, "one row more would be a Show 1 more row: just show it"
    assert_select ".stage__link input[type=search]", 1, "six is over five: the filter is there too"
    count = 7
    get dashboard_path
    assert_select ".stage__link fieldset > label.multi__option", 5
    assert_select ".stage__link details.multi__more > summary", text: /Show 2 more/
    assert_select ".stage__link .multi__more-list--scroll", 0
    assert_select ".stage__link input[type=search][hidden][data-project-filter-target=filter]", 1, "more than five: the filter is at the top"
  end

  test "a ticked project in the folded part keeps the list open" do
    project = make_project(@user, name: "", hackatime: nil)
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => (1..9).map { |n| { "name" => "p#{n}", "total_seconds" => 1000 - n } } } ] }
    connect_hackatime(@user)
    dashboard
    assert_select ".stage__link details.multi__more:not([open])"
    names = css_select(".stage__link input[name='hackatime_link[hackatime_projects][]']").map { |box| box["value"] }
    patch link_project_path(project), params: { hackatime_link: { hackatime_projects: [ names.last ] } }
    assert_response :redirect
    assert_equal [ names.last ], project.reload.hackatime_links.pluck(:hackatime_project)
  end

  test "with exactly one Hackatime project and no project the dashboard asks first: nothing is linked, the one row is ticked, and Link it makes the project" do
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => [ { "name" => "only-one", "total_seconds" => 60 } ] } ] }
    connect_hackatime(@user)
    @user.projects.destroy_all
    sign_in_as @user
    assert_no_difference -> { @user.projects.count } do
      get dashboard_path
    end
    assert_select ".stage__link .next-step__title", "Pick your project"
    assert_select ".stage__link input[name='hackatime_link[hackatime_projects][]'][value='only-one'][checked]", 1
    assert_select ".stage__link button", text: "Link it"
    assert_select ".toast", text: /Linked/, count: 0
    assert_difference -> { @user.projects.count }, 1 do
      patch link_projects_path, params: { hackatime_link: { hackatime_projects: [ "only-one" ] } }
    end
    assert_equal [ "only-one" ], Project.where(user_id: @user.id).last.hackatime_project_names
  end

  test "the guide pop-up is for new coders only (by their saved answer, or with no answer until a Hackatime project is linked), until they choose" do
    dashboard
    assert_select "dialog.modal--guide", 0, "someone who said they have coded a few times never sees it"
    %w[never little].each do |answer|
      @user.update_columns(coding_experience: answer)
      get dashboard_path
      assert_select "dialog.modal--guide h2", "Do you want to follow a guide for your project?"
      assert_select "dialog.modal--guide p", 0, "no body text"
      assert_select "dialog.modal--guide button", count: 2
      assert_select "dialog.modal--guide button", text: "Yes, guide me"
      assert_select "dialog.modal--guide form[target=_blank] button", text: "Yes, guide me" # the guide opens in a new tab; the dashboard stays
      assert_select "dialog.modal--guide form[target=_blank]", 1, "only Yes leaves the page"
      assert_select "dialog.modal--guide button", text: "No, I'll do it myself"
    end
    %w[few lots].each do |answer|
      @user.update_columns(coding_experience: answer)
      get dashboard_path
      assert_select "dialog.modal--guide", 0
    end
    @user.update_columns(coding_experience: nil)
    get dashboard_path
    assert_select "dialog.modal--guide h2", "Do you want to follow a guide for your project?"
    assert_select "dialog.modal--guide button", count: 2
    project = @user.projects.first || @user.projects.create!(name: "Guide check", kind: "game")
    HackatimeLink.create!(user: @user, project: project, hackatime_project: "guide-check", link_method: "manual")
    get dashboard_path
    assert_select "dialog.modal--guide", 0, "no answer, but a Hackatime project is linked"
    HackatimeLink.where(user: @user).delete_all
    @user.update_columns(coding_experience: "never")
    post dashboard_guide_path, params: { choice: "own" }
    assert_redirected_to dashboard_path
    assert_equal "own", @user.reload.guide_choice
    get dashboard_path
    assert_select "dialog.modal--guide", 0, "chosen once, it never comes back"
  end

  test "the free sticker is offered in a pop-up once unlocked, until it is claimed: a link to the sticker page and a Not now button" do
    unlock_sticker!(@user)
    dashboard
    assert_select "dialog#sticker-offer-dialog", 1
    assert_select "dialog#sticker-offer-dialog[data-controller=modal][data-modal-auto-open-value=true]", 1
    assert_select "dialog#sticker-offer-dialog h2", "Free sticker"
    assert_select "dialog#sticker-offer-dialog .redeem[data-hold-redeem-fallback-url-value='#{new_shop_sticker_path}'] button.redeem__button .redeem__label", text: "Claim", count: 1
    assert_select "dialog#sticker-offer-dialog .redeem[data-hold-redeem-instant-value=true] .redeem__hint:empty", 1, "one click, no Hold hint"
    assert_select "dialog#sticker-offer-dialog form#shop-redeem-sticker[action='#{shop_sticker_path}']", 1
    assert_select "dialog#sticker-offer-dialog form#shop-redeem-sticker input[name=prize_key]", 0
    assert_select "dialog#sticker-offer-dialog turbo-frame#address-card-sticker[loading=lazy]", 1
    assert_select "dialog#sticker-offer-dialog button[data-action='modal#close']", text: "Not now", count: 1
    assert_select "dialog#sticker-offer-dialog[data-modal-remember-value=sticker-offer]", 1, "put away for the rest of the session once closed"
    assert_select "dialog#sticker-offer-dialog[aria-labelledby=sticker-title][data-modal-see-through-value=true]", 1, "the item pop-up's sheet, see-through"
    assert_select "dialog#sticker-offer-dialog .item-sheet .item-sheet__stage .sticker-art img", 3
    assert_select "dialog#sticker-offer-dialog .item-sheet > .item-tag h2#sticker-title.item-tag__name", text: "Free sticker"
    assert_select "dialog#sticker-offer-dialog .item-tag__price", 0
    assert_select "dialog#sticker-offer-dialog .shop-sheet__close[aria-label=Close][data-action='modal#close']", 1

    claim_sticker_as @user
    get dashboard_path
    assert_response :success
    assert_select "dialog#sticker-offer-dialog", 0, "claimed: the offer never comes back"
    assert_select ".sticker-gate", 0, "claimed: nor does the bar"
  end

  test "before 15 counted minutes there is no sticker pop-up at all, only the progress element" do
    dashboard
    assert_select "dialog#sticker-offer-dialog", 0
    assert_select "[data-modal-remember-value=sticker-offer]", 0
    assert_select ".sticker-gate", 1
  end

  test "the sticker pop-up opens at exactly 900 seconds and not at 899" do
    @user.update_columns(signed_up_on: @today - 30)
    unlock_sticker!(@user, seconds: 899)
    dashboard
    assert_select "dialog#sticker-offer-dialog", 0
    unlock_sticker!(@user, seconds: 1)
    get dashboard_path
    assert_select "dialog#sticker-offer-dialog", 1
  end

  test "the sticker progress element: a real progress with a name, a value and words, under the gear, and a claim link that is hidden while locked" do
    unlock_sticker!(@user, seconds: 7 * 60)
    dashboard
    assert_select ".stage__gear .sticker-gate", 1
    assert_select ".sticker-gate progress.progress[data-variant=plate]#sticker-gate-bar[max='15'][value='7'][aria-valuetext='7 of 15 minutes'][aria-describedby='sticker-gate-text']", 1
    assert_select ".sticker-gate label.sticker-gate__label[for='sticker-gate-bar']", text: "Free sticker unlock", count: 1 # "unlock" is for assistive tech only
    assert_select ".sticker-gate label .visually-hidden", text: "unlock"
    assert_select ".sticker-gate .sticker-gate__text", text: "7 of 15 min"
    assert_select ".sticker-gate .sticker-gate__locked:not([hidden])", 1
    assert_select ".sticker-gate a.sticker-gate__claim[hidden][href='#{new_shop_sticker_path}'][data-shop-item-dialog-param=sticker-offer-dialog]", text: "Claim your free sticker", count: 1
    assert_select ".sticker-gate [style]", 0, "no inline styles (the CSP has none)"
    assert_select ".sticker-gate script", 0
  end

  test "at 0 minutes the progress element reads 0 of 15" do
    dashboard
    assert_select ".sticker-gate progress[value='0'][max='15']"
    assert_select ".sticker-gate .sticker-gate__text", text: "0 of 15 min"
  end

  test "once unlocked the progress element is the one claim link and the bar is put away" do
    unlock_sticker!(@user)
    dashboard
    assert_select ".sticker-gate a.sticker-gate__claim[href='#{new_shop_sticker_path}']:not([hidden])", text: "Claim your free sticker", count: 1
    assert_select ".sticker-gate .sticker-gate__locked[hidden]", 1
  end

  test "the live stage's poll carries the player's own sticker progress, and nothing once it is claimed" do
    unlock_sticker!(@user, seconds: 7 * 60)
    sign_in_as @user
    get boss_fighters_path
    assert_equal({ "unlocked" => false, "minutes" => 7, "target" => 15, "text" => "7 of 15 min", "label" => "7 of 15 minutes" }, response.parsed_body["sticker"])
    unlock_sticker!(@user, seconds: 8 * 60)
    get boss_fighters_path
    assert_equal true, response.parsed_body.dig("sticker", "unlocked")
    claim_sticker_as @user
    get boss_fighters_path
    assert response.parsed_body.key?("sticker")
    assert_nil response.parsed_body["sticker"]
  end

  test "the sticker pop-up is not shown over a new coder's guide question, and comes once they have chosen" do
    unlock_sticker!(@user)
    @user.update_columns(coding_experience: "never")
    dashboard
    assert_select "dialog.modal--guide", 1
    assert_select "dialog#sticker-offer-dialog", 0
    post dashboard_guide_path, params: { choice: "own" }
    get dashboard_path
    assert_select "dialog.modal--guide", 0
    assert_select "dialog#sticker-offer-dialog", 1
  end

  test "with the free sticker archived the dashboard offers nothing, not even the bar" do
    ShopItem.find_by!(key: "signup_sticker").update!(active: false)
    unlock_sticker!(@user)
    dashboard
    assert_select "dialog#sticker-offer-dialog", 0
    assert_select ".sticker-gate", 0
  end

  test "a project name that was cut short with an ellipsis gets no full stop after it" do
    project = make_project(@user, name: "A tool that automates something…")
    add_hours(@user, @today, 3700) # past the goal, with nothing coded on the linked Hackatime project yet
    dashboard
    assert_select "h2#stage-title", "Done for the day."

    code(@user, @today - 1, 1800)
    code(@user, @today - 2, 1800)
    get dashboard_path
    assert_select "h2#stage-title", "You have enough coding time to ship A tool that automates something…"
    assert_select "a.stage__cta[href='#{new_project_ship_path(project)}']"
  end

  # --- the boss and the fighters ---

  test "the boss's health, one circle per fighter of the last 24 hours and the headcount in words" do
    fill_in_everything(@user)
    3.times { |i| add_hours(build_user(created_on: @today - 30), @today, 1200 + i) }
    dashboard
    assert_select ".stage__crowd .stage__fan", 4, "one circle per person who coded in the last day, you included"
    assert_select ".stage__fan .stage__fighter", 4
    assert_select ".stage__fan a.stage__fighter[href^='https://hackclub.enterprise.slack.com/team/'][target=_blank]", 0, "nobody here has a Slack account, so nobody is a link"
    assert_select ".stage__tip-hint", 0
    assert_no_match(/warming up|Click to see/, response.body)
    assert_select ".stage__fan--you", 1
    assert_equal 1, response.body.scan(/4 people coded in the last day/).size, "the headcount is said once, in words"
    assert_select ".stage__art[alt]", 1
  end

  test "a boss with its own picture shows it on the stage with its own alt text" do
    boss = make_boss(boss_image: make_boss_image(alt: "A boss in a very big hat", width: 64, height: 32))
    dashboard
    assert_select "img.stage__art[src=?][alt=?]", boss.art_path, "A boss in a very big hat", 1
  end

  test "at most twelve fighters are drawn however many people coded" do
    make_boss
    15.times { add_hours(build_user(created_on: @today - 30), @today, 1200) }
    dashboard
    assert_select ".stage__fan:not(.stage__fan--you)", 12
    assert_includes response.body, "15 people coded in the last day"
  end

  test "no boss: the stage says so and still shows the prize and the next step" do
    dashboard
    assert_select ".stage--none .stage__none"
    assert_select ".stage__arena", 0
    assert_select ".stage__prize", 1
    assert_select "h2#stage-title", 1
  end

  test "a boss that is brought down is replaced at once: the stage shows its full-health successor, never a greyed fallen boss" do
    boss = make_boss(hp: 1, hp_per_hour_milli: 1_000)
    ship = ship_damage(@user, 2 * HOUR, on: @today) # a ship, not coding, is what hurts the boss
    assert Bosses::Assign.settle(ship).defeated?
    assert boss.reload.defeated?
    dashboard
    assert_select ".stage--defeated", 0
    assert_select ".stage--in-progress[data-boss-id='#{Boss.live.first.id}'] .stage__art"
    assert_select "progress#stage-boss-health[value='100']"
    assert_no_match(/Boss defeated\./, response.body)
  end

  test "the stage health bar says the HP left in words for assistive tech, and the plate says the HP left over the total" do
    make_boss(hp: 100, hp_per_hour_milli: 1_000)
    ship_damage(@user, 25 * HOUR, multiplier_milli: 1_000)
    dashboard
    assert_select "#stage-boss-summary", text: "Boss at 75% health, 75 of 100 HP left."
    assert_select ".stage__plate-text[data-boss-fighters-target=plate]", text: "75/100"
  end

  # --- the prize check ---

  test "a project short of hours shows today's progress bar in the button's spot, with no Change pace link; a button hides it" do
    make_project(@user)
    connect_hackatime(@user) # the bar shows only while Hackatime is connected
    add_hours(@user, @today, 600)
    dashboard
    assert_select ".stage__next #dash-today-text", /\d+ of \d+ min today/
    assert_select ".stage__prize-area #dash-goal", 0
    assert_select "a", text: "Change pace", count: 0
  end

  test "a button in the next-step spot hides today's progress bar" do
    fill_in_everything(@user) # a ship is sent (it takes no button), then a draft is started: its button shows
    code(@user, @today, 3600)
    Ships::Submit.call(project: @user.projects.last, submit: false, attributes: { description: "Cows" })
    dashboard
    assert_select ".stage__cta", 1
    assert_select "#dash-goal", 0
    assert_select "a", text: "Change pace", count: 0
  end

  test "an active streak bonus is not mentioned: plain time to the prize" do
    (1..3).each { |back| add_hours(@user, @today - back, 1500) }
    dashboard
    assert_no_match(/bonus/, css_select(".stage").text)
  end

  test "nobody else's pace, coins or prize shows in the corner" do
    other = build_user(created_on: @today - 30)
    other.update_columns(prize_key: "sticker_pack", onboarded_at: Time.current, pace_minutes: 240)
    give_coins(other, OTHER_COINS) # a number no record id in the page can equal (a project or ship id reaching 777 made this fail now and then)
    dashboard
    OTHER_COINS_SHOWN.each { |shown| assert_not_includes response.body, shown }
    assert_not_includes response.body, "240 minutes"
  end

  # --- the coin balance ---

  test "the coin balance shows under the prize and links to the armoury" do
    fill_in_everything(@user) # 30 coins, a prize chosen
    dashboard
    assert_select ".stage__prize-area div.stage__coins", count: 1
    assert_select ".stage__coins a", 0 # information, not a control
    assert_select ".stage__coins", /30 coins/
    assert_select ".stage__coins .visually-hidden", /You have/
    assert_select ".stage__coins .item-tag .item-tag__coin[alt='']"
    # the coin tag first, the prize propped up under it
    html = response.body
    assert_operator html.index("item-tag"), :<, html.index("stage__prize-box")
  end

  test "the coin balance is a coin and a number on the tag, and says it is the player's own when read aloud, as one sentence" do
    fill_in_everything(@user)
    dashboard
    assert_select ".stage__coins .item-tag__price", text: /\A30\b/
    text = css_select(".stage__coins").first.text.squish.sub(" .", ".") # the tag's own markup puts a space before the full stop; read aloud it is the same
    assert_equal "You have 30 coins.", text
  end

  test "the prize is a picture that opens its pop-up, and says its name and progress in words for assistive tech" do
    fill_in_everything(@user) # prize: the T-shirt, 50 coins
    dashboard
    name = Prize.find("tshirt").name
    assert_select "a.stage__prize[data-action='shop-item#open'][data-shop-item-dialog-param='shop-item-tshirt-dialog']", 1
    assert_select "a.stage__prize .visually-hidden", text: /#{Regexp.escape(name)}, .*Open its details\./, count: 1
    assert_select ".stage__prize-info", 0, "the name and price are in the pop-up, not under the picture"
  end

  test "the prize's pop-up is the Armoury's own, with one button: Swap prize, which goes to the Armoury" do
    fill_in_everything(@user)
    dashboard
    assert_select ".dashboard[data-controller='shop-item'] > dialog#shop-item-tshirt-dialog", 1
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions > *", 1
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions a[href='#{shop_path}']", text: "Swap prize"
    assert_select "dialog#shop-item-tshirt-dialog button[type=submit]", 0, "no Set as goal on your own goal"
    assert_select "dialog#shop-item-tshirt-dialog .item-tag__name", text: Prize.find("tshirt").name
  end

  test "with the coins for the goal the pop-up's main button is Redeem (the hold button) and Swap prize is the quieter one under it" do
    fill_in_everything(@user)
    verified!(@user)
    give_coins(@user, 30) # 60 in all: the T-shirt is 50
    dashboard
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions > *", 2
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions .redeem button.redeem__button[data-variant=primary]", 1
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions .redeem__label", text: "Redeem"
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions a[href='#{shop_path}'][data-variant=cream]", text: "Swap prize"
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions a[data-variant=primary]", 0
  end

  test "a locked player with the coins gets Redeem as a link to the order page, and Swap prize under it" do
    fill_in_everything(@user)
    @user.update_columns(verification_status: "needs_submission")
    give_coins(@user, 30)
    dashboard
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions a[href='#{shop_item_path('tshirt')}'][data-variant=primary]", text: "Redeem"
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions a[href='#{shop_path}']", text: "Swap prize"
  end

  test "without the coins Swap prize is the only button and the pop-up never opens by itself" do
    fill_in_everything(@user) # 30 coins, the T-shirt is 50
    dashboard
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions > *", 1
    assert_select "dialog#shop-item-tshirt-dialog .shop-sheet__actions a[data-variant=primary]", text: "Swap prize"
    assert_select "dialog#shop-item-tshirt-dialog[data-controller~=prize-ready]", 0
    assert_select "dialog#shop-item-tshirt-dialog[data-prize-ready-key-value]", 0
  end

  test "once the goal is affordable the pop-up opens by itself, once per player and prize (the key is the browser's to remember)" do
    fill_in_everything(@user)
    give_coins(@user, 30)
    dashboard
    assert_select "dialog#shop-item-tshirt-dialog[data-controller='modal prize-ready'][data-prize-ready-key-value='prize-ready:#{@user.id}:tshirt']", 1
    assert_equal 1, css_select("[data-prize-ready-key-value]").size
  end

  test "no goal prize, no pop-up and no auto-open marker" do
    fill_in_everything(@user)
    give_coins(@user, 30)
    @user.update_columns(prize_key: nil)
    dashboard
    assert_select "[data-prize-ready-key-value]", 0
  end

  test "the free prize has no pop-up: its picture goes to the Armoury" do
    fill_in_everything(@user)
    @user.update_columns(prize_key: "signup_sticker")
    dashboard
    assert_select "a.stage__prize[href='#{shop_path}']", 1
    assert_select "a.stage__prize[data-action]", 0
    assert_select "dialog[id^=shop-item-][id$=-dialog]", 0, "no prize pop-up (the free sticker's own offer pop-up is a different dialog)"
    assert_select "a.stage__prize .visually-hidden", text: /#{Regexp.escape(Prize.find("signup_sticker").name)}, free\. Open the armoury\./
  end

  test "the prize name is escaped" do
    fill_in_everything(@user)
    ShopItem.find_by!(key: "tshirt").update_columns(name: "<img src=x onerror=alert(1)> & Co")
    Prize.reload!
    dashboard
    assert_select "a.stage__prize .visually-hidden", text: /<img src=x onerror=alert\(1\)> & Co/
    assert_select "a.stage__prize img[src='x']", 0
    assert_not_includes response.body, "<img src=x"
  end

  test "a brand-new player sees 0 coins, with no prize chosen too" do
    @user.update_columns(prize_key: nil)
    dashboard
    assert_select ".stage__coins", /\A\s*(You have )?0 coins/
    assert_select ".stage__prize", 0
  end

  test "one coin is singular and thousands are delimited" do
    give_coins(@user, 1)
    dashboard
    assert_select ".stage__coins", /1 coin\b(?!s)/
    give_coins(@user, 1239)
    get dashboard_path
    assert_select ".stage__coins", /1,240 coins/
  end

  test "the coin balance shows with no boss too, and never someone else's" do
    other = build_user(created_on: @today - 30)
    give_coins(other, 4321)
    give_coins(@user, 55)
    dashboard
    assert_select ".stage .stage__coins", count: 1
    assert_select ".stage__coins", /55 coins/
    assert_not_includes response.body, "4,321"
  end

  # --- the health bar's plates and the goal bar, on a phone (stylesheet) ---

  def dashboard_css = Rails.root.join("app/assets/stylesheets/dashboard.css").read

  test "the 'what is left' plate is never cut short: only the boss's name may be ellipsised" do
    css = dashboard_css
    assert_no_match(/\.stage__plate\s*\{[^}]*max-width/m, css, "no plate may be capped to a share of the width")
    assert_match(/\.stage__plate:not\(\.stage__plate--name\)\s*\{\s*flex:\s*none;/, css, "the health plate keeps its full width")
    assert_match(/\.stage__plate:not\(\.stage__plate--name\) \.stage__plate-text\s*\{[^}]*overflow:\s*visible/m, css)
    assert_match(/\.stage__plate--name\s*\{\s*flex:\s*0 1 auto;/, css, "the boss's name gives way instead")
    assert_match(/\.stage__plate-text\s*\{[^}]*text-overflow:\s*ellipsis/m, css, "a long boss name still ellipsises")
  end

  test "the goal bar's last tick and its label end inside the bar, at the same margin as the left" do
    assert_match(/\.goal-tick--goal\.is-marked\s*\{\s*margin-inline-start:\s*-0\.25rem/, dashboard_css)
  end

  test "the fighter circles are larger when few people fight, and shrink to the plain size by six" do
    css = dashboard_css
    assert_match(/\.stage__crowd\s*\{\s*--boost:\s*2\.2;/, css)
    assert_match(/:nth-child\(6\)\)\s*\{\s*--boost:\s*1;/, css)
    assert_match(/--fsize:\s*min\(calc\(var\(--size\) \* var\(--boost, 1\)\), var\(--size-max\)\)/, css)
  end

  test "the plates keep markup the stylesheet depends on: a name plate and a health plate, both aria-hidden" do
    fill_in_everything(@user)
    dashboard
    assert_select ".stage__plates[aria-hidden='true'] .stage__plate.stage__plate--name", 1
    assert_select ".stage__plates .stage__plate:not(.stage__plate--name) .stage__plate-text", 1
  end

  # --- resilience and privacy ---

  test "a failing settle does not break the page and only its class is logged" do
    add_hours(@user, @today - 1, 900)
    original = Game::Settle.method(:call)
    Game::Settle.define_singleton_method(:call) { |*, **| raise ArgumentError, "secret detail Somebody <somebody@example.com>" }
    logged = capture_logs do
      dashboard
    end
    assert_select "section.stage"
    assert_includes logged, "dashboard settle failed error=ArgumentError"
    assert_not_includes logged, "somebody@example.com"
  ensure
    Game::Settle.define_singleton_method(:call, original)
  end

  test "no other user's name, email, Slack id, project or ship ever appears" do
    other = build_user(created_on: @today - 30)
    other.update_columns(display_name: "Zed Zebra-Person", email: "zed.person@example.com", slack_id: "U0ZEDSLACK",
                         prize_key: "tshirt", onboarded_at: Time.current, verification_status: "verified")
    other_project = make_project(other, name: "Zed's Secret Plans", hackatime: "zed-hackatime")
    code(other, @today - 1, 3600, hackatime: "zed-hackatime")
    submit_ship(other_project, description: "Zed secret description")
    give_coins(other, OTHER_COINS)
    add_hours(other, @today, 1500)
    fill_in_everything(@user)
    dashboard

    body = response.body
    [ "Zed", "zed.person", "Secret Plans", "zed-hackatime", *OTHER_COINS_SHOWN ].each { |secret| assert_not body.include?(secret), "the page leaked #{secret.inspect}" }
    assert_includes body, "2 people coded in the last day" # only a headcount: this user and the other one
  end

  # --- the streak on the goal bar and the multiplier on the coin tag ---

  def goal_bar_player!(pace:, today_minutes: 0, past_days: 0)
    make_project(@user)
    connect_hackatime(@user) # the bar shows only while Hackatime is connected, with a project short of a ship
    @user.update_columns(pace_minutes: pace)
    (1..past_days).each { |back| add_hours(@user, @today - back, 900) }
    add_hours(@user, @today, today_minutes * 60) if today_minutes.positive?
  end

  test "the goal bar runs to the player's pace and carries the 15-minute streak's mark, done once today reaches it" do
    goal_bar_player!(pace: 120, today_minutes: 7)
    dashboard
    assert_select "progress#dash-today-progress[max='7200'][value='420'][aria-describedby='dash-today-text dash-goal-marks']", 1
    assert_select "#dash-today-text", "7 of 120 min today"
    assert_select ".goal-card__track--streak .goal-streak-mark[data-goal-mark-percent-value='12.5'][aria-hidden=true]:not(.is-done)", 1
    assert_select ".goal-streak-mark__label", "15m"
    assert_select ".goal-tick--goal .goal-tick__full", "goal"
    assert_select "#dash-goal-marks.visually-hidden", "15-minute streak mark not yet. Daily goal 120 minutes, not yet."

    add_hours(@user, @today, 8 * 60)
    get dashboard_path
    assert_select ".goal-streak-mark.is-done", 1
    assert_select "#dash-goal-marks", /15-minute streak mark reached/
  end

  test "each production pace puts the streak mark where it belongs, and a 15-minute pace has none (the bar's end is the mark)" do
    goal_bar_player!(pace: 30)
    { 30 => "50.0", 60 => "25.0", 120 => "12.5", 180 => "8.33", 240 => "6.25" }.each do |pace, percent|
      @user.update_columns(pace_minutes: pace)
      dashboard
      assert_select ".goal-streak-mark[data-goal-mark-percent-value='#{percent}']", 1, "pace #{pace}"
      assert_select ".goal-tick--goal[data-goal-mark-percent-value='100.0']", 1
    end
    @user.update_columns(pace_minutes: 15)
    get dashboard_path
    assert_select ".goal-streak-mark", 0
    assert_select ".goal-card__track--streak", 0
  end

  test "with nothing else to choose (no pace but theirs finishes the prize) there is no Change goal, and the goal line is where focus goes back" do
    goal_bar_player!(pace: 60)
    prize = Prize.paid.max_by { |item| item.hours.to_f }
    @user.update_columns(prize_key: prize.key)
    ends_on = Onboarding::DailyTime.ends_on
    day = (0..120).map { |back| ends_on - back }.find { |date| Onboarding::DailyTime.offered_paces(prize.hours, today: date, ends_on: ends_on).empty? }
    travel_to(Time.utc(day.year, day.month, day.day, 12)) do
      @today = Hours::Days.today(@user)
      dashboard
      assert_select "#dash-goal", 1
      assert_select "a.goal-card__change", 0
      # A save in the pop-up can leave just one pace: the refreshed page has no link, so closing the pop-up puts focus on today's line instead of the body.
      assert_select "#dash-goal p#dash-today-text.goal-card__focus[tabindex='-1']", 1
      assert_select "#dash-goal + dialog#pace-dialog[data-modal-return-focus-value='.goal-card__change, .goal-card__focus']", 1
    end
  end

  test "Change goal opens onboarding's pace question in the pop-up, right after the bar" do
    travel_to Time.utc(2026, 12, 1, 12) # the pace grid shrinks as the event ends; the real clock would change the choices daily

    goal_bar_player!(pace: 60)
    dashboard
    assert_select "#dash-goal .goal-card__foot a.goal-card__change[href='#{onboarding_step_path('schedule', edit: 1)}'][data-turbo-frame=pace]", text: "Change goal"
    assert_select "#dash-goal + dialog#pace-dialog[data-variant~=goal][data-modal-frame-value=pace][data-modal-return-focus-value='.goal-card__change, .goal-card__focus'] turbo-frame#pace", 1
    assert_select ".goal-card__focus, #dash-today-text[tabindex]", 0, "with a link to go back to, the line is not focusable"
    assert_select "dialog#pace-dialog[data-action*='turbo:frame-load->modal#loaded']", 1
    assert_select "dialog#pace-dialog h2#pace-dialog-title", "How long can you code each day?"
  end

  test "the boost card sits under the coin tag and replaces the old streak chip and the earning plate: the streak track opens the streak pop-up" do
    Flipper.enable(:earning_boosts)
    goal_bar_player!(pace: 60)
    dashboard
    assert_select "[data-testid=streak-multiplier]", 0, "the streak-only chip is gone"
    assert_select "[data-testid=earning-line], .stage__earning", 0, "the earning plate is gone"
    assert_select ".stage__prize-area > .stage__coins + .boost-card[data-testid=boost-card]", 1

    add_hours(@user, @today - 1, 900)
    add_hours(@user, @today - 2, 900)
    add_hours(@user, @today - 3, 900)
    add_hours(@user, @today, 900)
    DailyResult.where(user_id: @user.id).delete_all # the first visit settled those days with no time
    get dashboard_path
    assert_select ".boost-card [data-testid=streak-days]", "4"
    assert_select ".boost-card [data-testid=streak-summary]", /\A4 days \u00b7 \+\d+(\.\d)?%\z/
    assert_select "dialog#streak-dialog h2", /Streak \+6\.7%/
    assert_select "dialog#streak-dialog [data-testid=boost-streak]", 1
  end

  test "the daily bar's 15-minute mark carries the flame: grey outline before the day counts, filled orange once it has" do
    Flipper.enable(:earning_boosts)
    goal_bar_player!(pace: 60)
    dashboard
    assert_select ".goal-streak-mark:not(.is-done) .goal-streak-mark__flame--off", 1
    assert_select ".goal-streak-mark__flame--on", 0
    add_hours(@user, @today, 900)
    DailyResult.where(user_id: @user.id).delete_all
    get dashboard_path
    assert_select ".goal-streak-mark.is-done .goal-streak-mark__flame--on", 1
    assert_select ".goal-streak-mark__flame--off", 0
  end

  # The owner: "it was also really wordy ... we can remove all the text and just add a multiplier". The words of the old streak card, its bonus sentence
  # and its pending-goal note never come back on the dashboard, in any state.
  REMOVED_COPY = [ /bonus coins/i, /ship bonus/i, /streak at risk/i, /freeze saved/i, /start a streak/i, /day streak/i,
                   /goal streak/i, /From tomorrow/i, /after today settles/i, /hours after midnight/i, /Today counts/i, /min to go/i, /Code \d+ more min/i,
                   /Ends at midnight/i, /Streak ended/i, /min streak/i, /Your streaks/i ].freeze

  test "none of the old streak card's words appear anywhere on the dashboard, with no streak, mid-streak, today met or after a freeze" do
    goal_bar_player!(pace: 120)
    states = [
      -> { },
      -> { (1..3).each { |back| add_hours(@user, @today - back, 900) } },
      -> { add_hours(@user, @today, 900) },
      -> { DailyResult.where(user_id: @user.id).delete_all; HourEntry.where(user_id: @user.id, local_date: @today - 1).delete_all }
    ]
    sign_in_as @user
    states.each_with_index do |change, index|
      change.call
      DailyResult.where(user_id: @user.id).delete_all
      get dashboard_path
      assert_response :success
      # The boosts pop-up (Armand, 2026-12-04) says streak words on purpose; the stage itself still never does.
      stage_only = response.body.gsub(%r{<dialog id="(?:streak|crew|merch)-dialog".*?</dialog>}m, "")
      REMOVED_COPY.each { |pattern| assert_no_match pattern, stage_only, "state #{index}: #{pattern.inspect} is back" }
    end
  end

  test "a typical user's dashboard runs a bounded number of queries" do
    fill_in_everything(@user)
    sign_in_as @user
    get dashboard_path # warm anything lazy (config, route caches)
    queries = count_queries { get dashboard_path }
    assert_response :success
    assert_operator queries, :<=, QUERY_BOUND, "dashboard ran #{queries} queries"
  end

  test "the number of queries does not grow with the number of days, ships or other users" do
    fill_in_everything(@user)
    sign_in_as @user
    get dashboard_path
    baseline = count_queries { get dashboard_path }

    (4..40).each { |back| add_hours(@user, @today - back, 900) }
    5.times { build_user(created_on: @today - 30).tap { |other| add_hours(other, @today, 900) } }
    more = count_queries { get dashboard_path }
    assert_operator more, :<=, baseline + 3, "baseline #{baseline}, with more data #{more}"
  end

  # --- the cascade for the one main button, with uncommitted time (Dashboard::Stage; GitHub on, Github::Commits stubbed) ---

  # Coding on the linked Hackatime project, credited (recorded) at `at`: what the uncommitted clock counts from.
  def code_at(date, seconds, at:)
    HourEntry.create!(user: @user, local_date: date, seconds: seconds, source: "manual", note: "test", hackatime_project: "space-farm",
                      idempotency_key: SecureRandom.hex(8), recorded_at: at)
  end

  # The player's commits found on GitHub, newest first, each at the given time (`since` is what the dashboard asks).
  def with_commits(*times, status: :ok)
    commits = times.map { |at| { message: "A commit", at: at.to_f } }
    result = Github::Result.new(status: status, commits: commits, repo: "octo/cat")
    stub_method(Github::Commits, :since, ->(**) { result }) { stub_method(Github::Commits, :today, ->(**) { result }) { yield } }
  end

  def cascade_player!(pace:)
    Rails.configuration.x.github.client_id = @github_client_id
    @project = make_project(@user)
    connect_hackatime(@user)
    @user.update_columns(pace_minutes: pace)
  end

  test "goal met with uncommitted time: Commit and ship opens the pop-up, and the goal bar gives way to it" do
    cascade_player!(pace: 60)
    code_at(@today - 1, 1800, at: 2.days.ago)
    code_at(@today, 3600, at: 1.hour.ago)
    with_commits(status: :no_connection) { dashboard }
    assert_select ".stage__next[data-step='commit'] button.stage__cta", "Commit and ship Space Farm"
    assert_select "#dash-goal", 0, "the row replaces the bar"
    assert_select "dialog#commit-dialog form[action='/auth/github']"
    assert_select "dialog#commit-dialog", text: /Skip for now/, count: 0
  end

  test "a commit found after the coding turns the button into Ship" do
    cascade_player!(pace: 60)
    code_at(@today - 1, 1800, at: 2.days.ago)
    code_at(@today, 3600, at: 1.hour.ago)
    with_commits(5.minutes.ago) { dashboard }
    assert_select ".stage a.stage__cta[href='#{new_project_ship_path(@project)}']", "Ship 1 hour 30 minutes on Space Farm"
    assert_select ".stage button.stage__cta", 0
  end

  test "coding after the last commit counts again; a commit from before the coding does not clear it" do
    cascade_player!(pace: 60)
    code_at(@today - 1, 1800, at: 2.days.ago)
    code_at(@today, 3600, at: 5.minutes.ago)
    with_commits(1.hour.ago) { dashboard }
    assert_select ".stage__next button.stage__cta", "Commit and ship Space Farm"
  end

  test "ten minutes of coding after the commit is nothing; eleven is a commit" do
    cascade_player!(pace: 60)
    code_at(@today - 1, 1800, at: 2.days.ago)
    code_at(@today, 3600, at: 2.hours.ago)
    code_at(@today, 600, at: 1.minute.ago)
    with_commits(30.minutes.ago) { dashboard }
    assert_select ".stage a.stage__cta", "Ship 1 hour 40 minutes on Space Farm"
    code_at(@today, 60, at: 30.seconds.ago)
    with_commits(30.minutes.ago) { get dashboard_path }
    assert_select ".stage__next button.stage__cta", "Commit and ship Space Farm"
  end

  test "over an hour uncommitted short of the goal is Commit, below an hour keeps working" do
    cascade_player!(pace: 240)
    code_at(@today - 1, 1800, at: 2.days.ago)
    code_at(@today, 3700, at: 1.minute.ago)
    with_commits(status: :no_connection) { dashboard }
    assert_select ".stage__next button.stage__cta", "Commit"
    HourEntry.where(user: @user, seconds: 3700).update_all(recorded_at: 2.hours.ago)
    code_at(@today, 1800, at: 1.minute.ago)
    with_commits(30.minutes.ago) { get dashboard_path }
    assert_select ".stage__cta", 0
    assert_select "#dash-goal", 1
  end

  test "I've committed starts the clock over, so the next commit step waits for new coding" do
    cascade_player!(pace: 60)
    @project.update!(repo_url: "https://gitlab.com/octo/cat")
    code_at(@today - 1, 1800, at: 2.days.ago)
    code_at(@today, 3600, at: 1.hour.ago)
    with_commits(status: :not_github) { dashboard }
    assert_select ".stage__next button.stage__cta", "Commit and ship Space Farm"
    with_commits(status: :not_github) { post committed_commit_path }
    assert_equal [ [ @project.id, "committed" ] ], CommitSkip.where(user: @user).pluck(:project_id, :kind)
    with_commits(status: :not_github) { get dashboard_path }
    assert_select ".stage a.stage__cta[href='#{new_project_ship_path(@project)}']", "Ship 1 hour 30 minutes on Space Farm"
    code_at(@today, 1200, at: 21.minutes.from_now) # a sync only counts as new coding for the time that has passed since the press
    with_commits(status: :not_github) { get dashboard_path }
    assert_select ".stage__next button.stage__cta", "Commit and ship Space Farm"
  end

  test "over 4.5 hours since the last ship asks for the commit before the goal is met, and ships once it is in" do
    cascade_player!(pace: 240)
    (1..5).each { |back| code_at(@today - back, 3300, at: (back + 1).days.ago) }
    code_at(@today, 600, at: 20.minutes.ago)
    with_commits(status: :no_connection) { dashboard }
    assert_select ".stage__next button.stage__cta", "Commit and ship Space Farm"
    with_commits(5.minutes.ago) { get dashboard_path }
    assert_select ".stage a.stage__cta[href='#{new_project_ship_path(@project)}']", "Ship 4 hours 45 minutes on Space Farm"
  end
end
