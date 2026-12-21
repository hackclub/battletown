require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/bosses_helper"
require_relative "../support/ships_test_support"
require_relative "../support/hackatime_helper"
require_relative "../support/quests_helper"

# The redesigned dashboard behind the flag `dashboard_v2` (app/views/dashboard/v2): the dispatch in DashboardController#show and the foundation of its stage.
# Flag off, the page is the one dashboard_test.rb covers (and this file only checks nothing v2 leaks into it).
class DashboardV2Test < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include BossesHelper
  include ShipsTestSupport
  include HackatimeHelper
  include QuestsHelper

  # The clock is pinned (the program ends on 31 Dec 2026: on the real date after it, the strip's days and the prize's need are not what these tests describe).
  NOW = Time.utc(2026, 12, 10, 12)

  setup do
    travel_to NOW
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30)
    @github_client_id = Rails.configuration.x.github.client_id
    Rails.configuration.x.github.client_id = nil
  end

  teardown do
    Rails.configuration.x.github.client_id = @github_client_id
    stop_fake_hackatime
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def dashboard(**params)
    sign_in_as @user
    get dashboard_path(**params)
    assert_response :success
  end

  # The v2 page for tests that ask for it more than once (the flag stays on for the whole test).
  def v2_dashboard(**params)
    Flipper.enable(:dashboard_v2)
    dashboard(**params)
  end

  # A player with a streak, a boss, coins, a project with a ship, Hackatime and a prize: everything the stage can draw.
  def fill_in_everything
    (1..3).each { |back| add_hours(@user, @today - back, 1500) }
    add_hours(@user, @today, 1000)
    make_boss(hp: 100, hp_per_hour_milli: 1_000) unless Boss.live.exists?
    give_coins(@user, 30)
    project = make_project(@user)
    code(@user, @today - 1, 3600)
    submit_ship(project)
    connect_hackatime(@user)
    @user.update_columns(prize_key: "tshirt")
  end

  # --- the flag ---

  test "flag off: the dashboard is the one it always was, with nothing of v2 on it" do
    fill_in_everything
    dashboard
    assert_select "section.stage.on-map", 1
    assert_select ".stage--v2, .dashboard--v2", 0
    assert_select "section.stage > .stage__prize-area", 1
    assert_select "section.stage .stage__next", 1
  end

  test "flag on: the dashboard is the v2 one, under the same heading and the same wrapper" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    assert_select "h1", text: "Dashboard", count: 1
    assert_select "div.dashboard.dashboard--v2[data-controller='shop-item']", 1
    assert_select "section.stage.stage--v2.on-map[aria-labelledby='stage-title']", 1
    assert_select "section.stage.stage--in-progress.stage--v2", 1
    assert_select "section.stage:not(.stage--v2)", 0
  end

  test "flag on for the admins group only: an admin sees v2 and a player does not (the actor is passed)" do
    ENV["ADMIN_HCA_UIDS"] = @user.hca_uid
    Flipper.enable_group(:dashboard_v2, :admins)
    dashboard
    assert_select ".stage--v2", 1

    delete logout_path
    @user = users(:new_user)
    @user.update_columns(onboarded_at: Time.current, onboarding_step: 4, slack_id: "U0NOTADMIN")
    sign_in_as @user
    get dashboard_path
    assert_response :success
    assert_select ".stage--v2", 0
  end

  # --- the stage ---

  test "the stage's children are in reading order: the heading, the top row, the calendar panel, the gear, the boss bar, the arena, then the band" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    order = css_select("section.stage--v2 > *").map { |node| node["id"].presence || node["class"].to_s.split.first }
    assert_equal %w[stage-title stage__prize-area cal stage__gear stage__top stage__arena stage__next], order
    assert_select "section.stage--v2 .stage__top progress#stage-boss-health", 1
    assert_select "section.stage--v2 .stage__arena .stage__fighter", minimum: 1
    assert_select "section.stage--v2 .stage__week a.stage__prize--cell", 1
    assert_select "section.stage--v2 .stage__gear [data-controller~='account-menu']", minimum: 1
  end

  test "the boss controllers sit on the v2 stage as they do on the old one" do
    make_boss(hp: 100, hp_per_hour_milli: 1_000)
    with_feature(:dashboard_v2) { dashboard }
    assert_select "section.stage--v2[data-controller~='boss-fighters'][data-boss-fighters-url-value='/boss/fighters'][data-boss-id]", 1
  end

  test "no boss: the message, no arena, and the prize still in the strip" do
    @user.update_columns(prize_key: "tshirt")
    with_feature(:dashboard_v2) { dashboard }
    assert_select "section.stage--v2.stage--none", 1
    assert_select ".stage__top .stage__none", text: "A boss is on its way."
    assert_select ".stage__arena", 0
    assert_select ".stage__top a.stage__prize", 0
    assert_select ".stage__week a.stage__prize--cell", 1
  end

  # --- the pop-ups ---

  test "the streak pop-up is on the page with the earning boosts off" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    assert_not Features.enabled?(:earning_boosts)
    assert_select "dialog#streak-dialog", 1
  end

  test "the streak pop-up is on the page with the earning boosts on too, once" do
    fill_in_everything
    Flipper.enable(:earning_boosts)
    with_feature(:dashboard_v2) { dashboard }
    assert_select "dialog#streak-dialog", 1
    assert_select "dialog#merch-dialog", 0
  end

  test "the prize's pop-up is on the page for a paid prize" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    assert_select "dialog[id^='shop-item-'][id$='-dialog']", 1
  end

  test "the commit pop-up is there for /dashboard?commit=1 when GitHub is set up, and absent otherwise" do
    Rails.configuration.x.github.client_id = "test-client"
    make_project(@user)
    connect_hackatime(@user)
    result = Github::Result.new(status: :no_connection, commits: [], repo: nil)
    stub_method(Github::Commits, :since, ->(**) { result }) do
      stub_method(Github::Commits, :today, ->(**) { result }) do
        with_feature(:dashboard_v2) { dashboard(commit: 1) }
        assert_select "dialog#commit-dialog[data-modal-auto-open-value=true]", 1
        get dashboard_path
        assert_select "dialog#commit-dialog", 0
      end
    end
  end

  test "with commits unseen the step is Connect GitHub, and its pop-up is the commit pop-up's own Connect GitHub step; ahead of nothing else" do
    Rails.configuration.x.github.client_id = "test-client"
    make_project(@user)
    connect_hackatime(@user)
    Flipper.enable(:dashboard_v2)
    sign_in_as @user
    { no_connection: "Connect GitHub.", no_repo: "Pick your repo." }.each do |status, heading|
      result = Github::Result.new(status: status, commits: [], repo: nil)
      stub_method(Github::Commits, :since, ->(**) { result }) do
        stub_method(Github::Commits, :today, ->(**) { result }) do
          get dashboard_path
          assert_response :success
          assert_select "dialog#commit-dialog", 1
          assert_select "dialog#commit-dialog[data-modal-auto-open-value=true]", 0
          assert_select "dialog#commit-dialog .boosts__big", text: heading
        end
      end
    end
  end

  test "the commit DM's /dashboard?commit=1 never says the commit is in for a player whose commits cannot be seen" do
    Rails.configuration.x.github.client_id = "test-client"
    @user.update_columns(github_opt_out_at: Time.current)
    coding(7200)
    result = Github::Result.new(status: :no_connection, commits: [], repo: nil)
    stub_method(Github::Commits, :since, ->(**) { result }) do
      stub_method(Github::Commits, :today, ->(**) { result }) do
        v2_dashboard(commit: 1)
        assert_select "dialog#commit-dialog .boosts__big", text: "Paste your git link."
        assert_select "dialog#commit-dialog", text: /Your commit is in/, count: 0
        assert_select "dialog#commit-dialog form[action=?]", commit_link_path
        assert_select "dialog#commit-dialog form[action=?]", committed_commit_path, 0
      end
    end
  end

  test "?commit=1 shows Connect GitHub to a player who is not connected, even at the ship mark" do
    Rails.configuration.x.github.client_id = "test-client"
    coding(Dashboard::NextStep::LONG_WINDOW.to_i)
    result = Github::Result.new(status: :no_connection, commits: [], repo: nil)
    stub_method(Github::Commits, :since, ->(**) { result }) do
      stub_method(Github::Commits, :today, ->(**) { result }) do
        v2_dashboard(commit: 1)
        assert_select "dialog#commit-dialog .boosts__big", text: "Connect GitHub."
        assert_select "dialog#commit-dialog", text: /Your commit is in/, count: 0
      end
    end
  end

  test "with GitHub answering there is no connect step and no commit pop-up" do
    Rails.configuration.x.github.client_id = "test-client"
    make_project(@user)
    connect_hackatime(@user)
    Flipper.enable(:dashboard_v2)
    sign_in_as @user
    result = Github::Result.new(status: :ok, commits: [], repo: "octo/cat")
    stub_method(Github::Commits, :since, ->(**) { result }) do
      get dashboard_path
      assert_select "dialog#commit-dialog", 0
    end
  end


  # --- the default screen: the top row, the day strip, the prize cell, the streak chip ---

  # The player's own hours on a project that can ship: `window` seconds of coding since the last ship (recorded, so the ship window and the marks have something to read).
  def coding(window, pace: 300)
    @user.update_columns(pace_minutes: pace, prize_key: "tshirt")
    project = make_project(@user)
    connect_hackatime(@user)
    code(@user, @today - 1, window) if window.positive?
    project
  end

  test "the top row holds the coin tag and the day strip, with the prize's cell at its end" do
    fill_in_everything
    v2_dashboard
    assert_select "section.stage--v2 > .stage__prize-area.stage__hud .stage__coins .item-tag", 1
    assert_select ".stage__hud .stage__coins .visually-hidden", text: /You have/
    assert_select ".stage__hud .stage__week ol.week__days[aria-label='Your week']", 1
    assert_select ".stage__week > a.stage__prize.stage__prize--cell", 1
    assert_select ".stage__arena a.stage__prize, .stage__arena .stage__prize", 0, "the prize left the hill for the strip"
  end

  test "the strip: three days back, today, three ahead, each a real button for the calendar with its words" do
    fill_in_everything
    @user.update_columns(prize_key: nil) # a prize close by would end the strip at its own cell
    v2_dashboard
    cells = css_select(".week__days > li")
    assert_equal 7, cells.size
    assert_equal [ "past" ] * 3 + [ "today" ] + [ "future" ] * 3, cells.map { |li| li["class"][/week-day--(past|today|future)/, 1] }
    assert_select ".week__days li > button.week-day__cell[type=button][aria-haspopup=dialog][aria-controls=calendar-dialog][aria-expanded=false]", 7
    assert_select ".week__days li[aria-current=date]", 1
    assert_select ".week__days li.week-day--today .week-day__tag", text: "today"
    dates = css_select(".week__days button").map { |button| button["data-calendar-date"] }
    assert_equal ((@today - 3)..(@today + 3)).map(&:iso8601), dates
    # What the eye reads is aria-hidden; the sentence is for everyone else.
    assert_select ".week-day__cell .week-day__dow[aria-hidden=true]", 7
    assert_select ".week-day__cell .visually-hidden", text: /Today, .*: .*goal (met|not met yet)\./
    assert_select ".week-day--future .week-day__need", text: "needed", count: 3
    assert_select ".week-day--future .visually-hidden", text: /\A.*: about .* needed\.\z/, count: 3
  end

  test "past days show the time worked, a day that met its goal in green with the words saying so, and a day before sign-up is empty" do
    @user.update_columns(pace_minutes: 60, signed_up_on: @today - 2, created_at: (@today - 2).in_time_zone("UTC"))
    add_hours(@user, @today - 1, 3700) # an hour and a minute: the goal (the pace's 60 minutes) is met
    v2_dashboard
    assert_select "li.week-day--blank", 1, "three days back is before they signed up"
    assert_select "li.week-day--blank .week-day__value", 0
    assert_select "li.week-day--blank .visually-hidden", text: /before you joined/
    yesterday = css_select(".week__days li")[2]
    assert_includes yesterday["class"], "week-day--met"
    assert_equal "1h 1m", yesterday.at_css(".week-day__value").text
    assert_match(/1 hour 1 minute worked, goal met\./, yesterday.at_css(".visually-hidden").text)
    two_back = css_select(".week__days li")[1]
    assert_not_includes two_back["class"], "week-day--met"
    assert_equal "0m", two_back.at_css(".week-day__value").text
    assert_match(/nothing worked, goal not met\./, two_back.at_css(".visually-hidden").text)
  end

  test "today's cell carries the time so far, green once its goal is met" do
    @user.update_columns(pace_minutes: 30)
    add_hours(@user, @today, 1200)
    v2_dashboard
    today = css_select(".week__days li.week-day--today").first
    assert_equal "20m", today.at_css(".week-day__value").text
    assert_not_includes today["class"], "week-day--met"
    add_hours(@user, @today, 2400)
    get dashboard_path
    today = css_select(".week__days li.week-day--today").first
    assert_equal "1h", today.at_css(".week-day__value").text
    assert_includes today["class"], "week-day--met"
    assert_match(/goal met\./, today.at_css(".visually-hidden").text)
  end

  test "a narrowing strip drops the far days first: near, mid and far classes" do
    v2_dashboard
    classes = css_select(".week__days li").map { |li| li["class"][/week-day--(near|mid|far)/, 1] }
    assert_equal %w[far mid near near near mid far], classes
  end

  test "the prize cell: the date it lands over the picture, the same pop-up as the prize on the hill had, and its words" do
    fill_in_everything
    v2_dashboard
    cell = css_select("a.stage__prize--cell").first
    assert_equal shop_path, cell["href"]
    assert_equal "shop-item#open", cell["data-action"]
    assert_equal "shop-item-tshirt-dialog", cell["data-shop-item-dialog-param"]
    assert_select "a.stage__prize--cell .stage__prize-date[aria-hidden=true]", text: /\A(\w{3} \d{1,2}|Ready|After \d{1,2} \w{3})\z/
    assert_select "a.stage__prize--cell .stage__prize-box .stage__prize-image, a.stage__prize--cell .stage__prize-box .stage__prize-emoji", 1
    assert_select "a.stage__prize--cell .visually-hidden", text: /Open its details\.\z/
    assert_select "dialog#shop-item-tshirt-dialog", 1
  end

  test "the prize cell says Ready when the coins are there, and says nothing of a prize when there is none" do
    @user.update_columns(prize_key: "tshirt")
    give_coins(@user, 100_000)
    v2_dashboard
    assert_select "a.stage__prize--cell .stage__prize-date", text: "Ready"
    @user.update_columns(prize_key: nil)
    get dashboard_path
    assert_select "a.stage__prize--cell", 0
    assert_select ".week__dots", 0
  end

  test "the streak chip is a button that opens the streak pop-up, the multiplier and days in words for assistive tech" do
    fill_in_everything
    v2_dashboard
    assert_select ".stage__gear > .stage__gear-bar > button.streak-chip[type=button][aria-haspopup=dialog][data-action='shop-item#open'][data-shop-item-dialog-param='streak-dialog']", 1
    chip = css_select("button.streak-chip").first
    assert_match(/\AStreak: ×\d\.\d\d, \d+ days?.* Open the streak details\.\z/, chip["aria-label"])
    assert_select ".streak-chip .streak-chip__text[aria-hidden=true] .streak-chip__mult", text: /\A×\d\.\d\d\z/
    assert_select ".streak-chip .streak-chip__flame", 1
    assert_select ".stage__gear-bar [data-controller~='account-menu']", minimum: 1
    assert_select "dialog#streak-dialog", 1
  end

  test "no streak running: the chip still opens the pop-up and says so plainly" do
    v2_dashboard
    assert_select "button.streak-chip[data-shop-item-dialog-param='streak-dialog'] .streak-chip__mult", text: "Streak"
    assert_match(/\AStreak: .* Open the streak details\.\z/, css_select("button.streak-chip").first["aria-label"])
  end

  # --- the Quests card ---

  test "the Quests card (flag quests): a visible Quests heading over the same rows, and nothing without the flag" do
    travel_back # the quests have their own clock (travel_to with a block cannot nest)
    travel_to QuestsHelper::NOW do
      today = Hours::Days.today(@user)
      @user.update_columns(created_at: (today - 30).in_time_zone("UTC"), signed_up_on: today - 30)
      %w[easy medium hard].each { |difficulty| make_quest(starts_on: today, difficulty: difficulty) }
      Flipper.enable(:dashboard_v2)
      sign_in_as @user
      get dashboard_path
      assert_select ".stage__quests", 0, "flag quests off"
      Flipper.enable(:quests)
      get dashboard_path
      assert_select ".stage__gear-flow .stage__quests section.stage__quest-rows h2#stage-quests-title.stage__quests-title", text: "Quests"
      assert_select ".stage__quest-rows .quest-row", 3
      assert_select ".stage__quests-open[data-action='quest-sheet#open']", 1
      assert_select "dialog.modal--quests h2#quest-sheet-title", text: "Quests"
      assert_select "h2.visually-hidden", text: "Today's quests", count: 0
    end
  end

  # --- the band: the bar and its marks ---

  test "the bar is one native progress with a label, a text and a description in words; the marks are placed by goal-mark, never by a style" do
    coding(0)
    code(@user, @today, 2 * 3600 + 5 * 60)
    v2_dashboard
    assert_select ".stage__next[data-step='wait'] .ship-bar", 1
    bar = css_select("progress#ship-progress").first
    assert_equal "18000", bar["max"], "the bar runs to the daily goal (5h here)"
    assert_equal "7500", bar["value"]
    assert_equal "ship-marks-words", bar["aria-describedby"]
    assert_select "label[for=ship-progress].visually-hidden", text: "Coding on Space Farm today"
    assert_match(/\A2h 05m coded on Space Farm today, of 5h daily goal\z/, bar.text.strip)
    assert_select "p#ship-marks-words.visually-hidden", text: /Streak mark, 15m.*Commit mark, 1h.*Commit mark, 2h.*Commit mark, 3h.*Ship mark, 4h 30m: not yet\..*Daily goal mark, 5h: not yet\./
    marks = css_select("ol.ship-marks > li.ship-mark")
    assert_equal %w[streak commit commit commit goal], marks.map { |li| li["class"][/ship-mark--(\w+)/, 1] }, "the ship mark (4h 30m) is 30m from the goal's end and joined to it"
    assert_equal [ "5.0", "20.0", "40.0", "60.0", "100.0" ], marks.map { |li| li["data-goal-mark-percent-value"] }
    assert marks.all? { |li| li["data-controller"] == "goal-mark" }
    assert_select ".ship-now[data-controller=goal-mark][data-goal-mark-percent-value='41.67']", text: "2h 05m"
    assert_select ".stage__next [style]", 0
  end

  test "the ship mark moves left by the time coded before today: 2h 30m earlier puts it at 2h, and its words say both" do
    coding(0)
    code(@user, @today - 1, 2 * 3600 + 30 * 60)
    v2_dashboard
    assert_equal %w[streak commit ship commit goal], css_select("ol.ship-marks > li.ship-mark").map { |li| li["class"][/ship-mark--(\w+)/, 1] }, "the commit marks on both sides of the ship mark stay; the 2h one is joined to it"
    assert_select "li.ship-mark--ship.ship-mark--align-center[data-goal-mark-percent-value='40.0'] small", text: "2h"
    assert_select "li.ship-mark--ship b", text: /Ship · Commit/
    assert_select "p#ship-marks-words", text: /Ship mark, 2h today \(4h 30m since your last ship\): not yet\. Commit mark, 2h.*Commit mark, 3h.*Daily goal mark, 5h/
    assert_select "progress#ship-progress[max='18000']", 1
  end

  test "with 4h 30m coded before today the ship mark is at the start, pink, and its label starts there" do
    coding(Dashboard::NextStep::LONG_WINDOW.to_i + 300)
    v2_dashboard
    assert_select "li.ship-mark--ship.ship-mark--align-start.is-due[data-goal-mark-percent-value='0.0']", 1
    assert_select "li.ship-mark--goal", 1, "the daily goal's end stays"
    assert_select "p#ship-marks-words", text: /Ship mark, now \(4h 30m since your last ship\): reached, time to ship\./
  end

  test "a 1h goal: the bar ends at the daily goal, the ship mark is off the bar, and the goal mark turns done once today reaches it" do
    coding(0, pace: 60)
    code(@user, @today, 30 * 60)
    v2_dashboard
    assert_select "progress#ship-progress[max='3600'][value='1800']", 1
    assert_equal %w[streak goal], css_select("ol.ship-marks > li.ship-mark").map { |li| li["class"][/ship-mark--(\w+)/, 1] }
    assert_select "li.ship-mark--goal.ship-mark--align-end[data-goal-mark-percent-value='100.0'] b", text: /Commit · Daily goal/
    assert_select "li.ship-mark--goal.is-done", 0
    code(@user, @today, 30 * 60)
    get dashboard_path
    assert_select "li.ship-mark--goal.is-done", 1
    assert_select "p#ship-marks-words", text: /Daily goal mark, 1h: reached\./
  end

  test "the commit marks: gold for a commit found for them, pink due for the latest passed with none, grey missed for an earlier one, neutral while GitHub cannot be seen" do
    Rails.configuration.x.github.client_id = "test-client"
    coding(0)
    code_at = ->(hour, minute) { HourEntry.create!(user: @user, local_date: @today, seconds: 3600, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8), recorded_at: Time.utc(@today.year, @today.month, @today.day, hour, minute)) }
    code_at.call(9, 0)
    code_at.call(10, 30)
    HourEntry.where(user_id: @user.id, local_date: @today - 1).delete_all
    Flipper.enable(:dashboard_v2)
    sign_in_as @user
    result = Github::Result.new(status: :ok, commits: [ { message: "A commit", at: Time.utc(@today.year, @today.month, @today.day, 9, 30).to_f } ], repo: "octo/cat")
    stub_method(Github::Commits, :since, ->(**) { result }) do
      get dashboard_path
    end
    assert_response :success
    commits = css_select("li.ship-mark--commit").map { |li| li["class"].split & %w[is-done is-due] }
    assert_equal [ [ "is-done" ], [ "is-due" ], [] ], commits
    assert_select "li.ship-mark--commit.is-due .ship-mark__due", text: "due", count: 1
    assert_select "p#ship-marks-words", text: /Commit mark, 1h: commit found\..*Commit mark, 2h: due, no commit found yet\..*Commit mark, 3h: not yet\./
    unseen = Github::Result.new(status: :no_connection, commits: [], repo: nil)
    stub_method(Github::Commits, :since, ->(**) { unseen }) { get dashboard_path }
    assert_select "li.ship-mark--commit.is-due, li.ship-mark--commit.is-done, li.ship-mark--commit.is-missed", 0, "no commits can be seen: no mark is pink, gold or grey"
    # No commit at all, and coding has passed the 2h mark: the 1h mark is missed (a quiet grey pill, same place as "due"), the 2h mark is the one due.
    none = Github::Result.new(status: :ok, commits: [], repo: "octo/cat")
    HourEntry.create!(user: @user, local_date: @today, seconds: 600, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8), recorded_at: Time.utc(@today.year, @today.month, @today.day, 11))
    stub_method(Github::Commits, :since, ->(**) { none }) { get dashboard_path }
    assert_equal [ [ "is-missed" ], [ "is-due" ], [] ], css_select("li.ship-mark--commit").map { |li| li["class"].split & %w[is-done is-due is-missed] }
    assert_select "li.ship-mark--commit.is-missed .ship-mark__due--missed", text: "missed", count: 1
    assert_select "li.ship-mark--commit.is-due .ship-mark__due", text: "due", count: 1
    assert_select "p#ship-marks-words", text: /Commit mark, 1h: missed, no commit found\..*Commit mark, 2h: due, no commit found yet\..*Commit mark, 3h: not yet\./
  end

  test "the streak mark turns gold once today's streak day counts" do
    coding(600)
    v2_dashboard
    assert_select "li.ship-mark--streak.is-done", 0
    add_hours(@user, @today, 900)
    get dashboard_path
    assert_select "li.ship-mark--streak.is-done", 1
  end

  test "the bar shows only today's coding: a day before fills nothing, and the ship mark is pink once the window reaches 4h 30m" do
    coding(Dashboard::NextStep::LONG_WINDOW.to_i + 300)
    v2_dashboard
    bar = css_select("progress#ship-progress").first
    assert_equal "0", bar["value"]
    assert_select ".ship-now", text: "0m"
    assert_select "li.ship-mark--ship.is-due", 1, "the ship button and the mark go by the whole window"
  end

  test "the ship mark is pink once today's coding reaches 4h 30m, and the bar's value stops at its end" do
    coding(0)
    code(@user, @today, Dashboard::NextStep::LONG_WINDOW.to_i + 300)
    v2_dashboard
    assert_select "li.ship-mark--goal.is-due", 1, "the ship mark (4h 30m) is joined to the goal's end, and due"
    bar = css_select("progress#ship-progress").first
    assert_equal "4h 35m", css_select(".ship-now").first.text.strip
    assert_select "li.ship-mark--goal.is-due .ship-mark__due", text: "due", count: 1
    assert_select "li.ship-mark--streak .ship-mark__due", 0, "the streak mark never says due"
  end

  # What the browser showed at 1440x900 (S7): the stage is on the map, where the page's muted text and focus colours are cream, so a light surface in it must
  # bring its own, and the Quests card keeps the narrow column's type at every width. A stylesheet cannot be rendered here, so these read the rules.
  test "the light surfaces of the v2 stage do not take the map's cream muted text" do
    sheet = Rails.root.join("app/assets/stylesheets/dashboard_v2.css").read
    assert_match(/\.stage--v2 \.week-day__dow \{[^}]*color: var\(--color-muted-on-light\)/, sheet, "the weekday over a cream day cell is dark")
    assert_match(/\.stage--v2 \.cal__panel \{[^}]*--color-text-muted: var\(--color-muted-on-light\)/, sheet, "the calendar panel's small print is dark")
    assert_match(/\.stage--v2 \.stage__quest-rows \.quest-row__title \{ font-size: 1rem; \}/, sheet, "the Quests card's titles fit its narrow column")
    assert_match(/@media \(min-width: 64rem\) and \(max-width: 89\.99rem\), \(min-width: 64rem\) and \(max-height: 46\.24rem\) \{\s*\.stage--v2 \.stage__quest-rows \{ display: none; \}/, sheet, "up to 90rem (1440px) or under 740px tall the card would reach under the centred boss bar, so the marker and its sheet stand in for it")
    assert_match(/\.stage--v2 \.ship-spot \.next-step__row \{[^}]*inline-size: auto/, sheet, "the Ship button is the small one under the bar")
  end

  test "the project's name is a menu button above the bar, and the menu holds the link to its page" do
    project = coding(600)
    v2_dashboard
    assert_select ".stage__next summary.stage__edit .stage__edit-name", text: "Space Farm"
    assert_select ".stage__next .project-switch a[role=menuitem][href=?]", edit_project_path(project.id, from: "dashboard"), text: "Edit this project"
    assert_select ".stage__gear-bar .account-menu__items a[role=menuitem][href=?]", projects_path, text: "Projects"
  end

  # --- the one spot for a button ---

  test "no button before the ship mark, whatever the day's goal" do
    coding(Dashboard::NextStep::LONG_WINDOW.to_i - 600)
    add_hours(@user, @today, 3 * 3600)
    v2_dashboard
    assert_select ".stage__next a.stage__cta, .stage__next button.stage__cta", 0
    assert_select "h2#stage-title", text: /\AAbout 10 minutes of coding until you can ship Space Farm\.\z/
  end

  test "at the ship mark the spot is the Ship button, a link to the ship form" do
    project = coding(Dashboard::NextStep::LONG_WINDOW.to_i)
    v2_dashboard
    assert_select ".stage__next[data-step='ship'] a.stage__cta[href='#{new_project_ship_path(project.id)}'] .next-step__label", text: "Ship Space Farm"
    assert_select "h2#stage-title", text: "You have enough coding time to ship Space Farm."
    assert_select ".stage__next .ship-bar", 1
  end

  test "no Hackatime project linked and none seen: the connect step, no bar" do
    v2_dashboard
    assert_select ".stage__next[data-step='guide-connect'] [data-controller='hackatime-watch'] form[action='/auth/hackatime'] .next-step__label", text: "Connect Hackatime"
    assert_select ".ship-bar", 0
    assert_select ".stage__next a.stage__edit", 0
  end

  test "connected, nothing seen yet: the plain start-coding line" do
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => [] } ] }
    connect_hackatime(@user)
    v2_dashboard
    assert_select ".stage__next[data-step='guide-code'] .stage__start .next-step__note", text: "Hackatime is linked. Start coding to connect your projects."
    assert_select ".ship-bar", 0
  end

  test "Hackatime has seen a project and none is linked: the picker, in the button's spot" do
    fake = start_fake_hackatime
    fake.on("GET", "/api/v1/authenticated/projects") { |_| [ 200, { "projects" => [ { "name" => "space-farm", "total_seconds" => 60 }, { "name" => "second", "total_seconds" => 60 } ] } ] }
    connect_hackatime(@user)
    v2_dashboard
    assert_select ".stage__next[data-step='link'] form.stage__link .next-step__title", text: "Pick your project"
    assert_select ".stage__link input[value='space-farm']", 1
    assert_select ".ship-bar", 0
  end

  test "a ship that needs changes: its to-dos, then the step to fix it, under the bar" do
    project = make_project(@user)
    code(@user, @today - 3, 3600)
    ship = submit_ship(project)
    Ships::RequestChanges.call(ship: ship, reviewer: users(:new_user), todos: [ "The demo link does not open." ])
    connect_hackatime(@user)
    v2_dashboard
    assert_select ".stage__next[data-step='fix']"
    assert_select ".stage__next .changes-todos label", text: "The demo link does not open."
    assert_select ".stage__next a.stage__cta[href='#{new_project_ship_path(project, from: ship.id)}'] .next-step__label", text: "Your ship needs changes"
    assert_select ".stage__next .ship-bar", 1
  end

  test "a rejected ship: start your next project, with a link to see it, and no bar" do
    project = make_project(@user)
    code(@user, @today - 3, 3600)
    ship = submit_ship(project)
    Ships::Reject.call(ship: ship, reviewer: users(:new_user), reason: "Not a real project.")
    connect_hackatime(@user)
    v2_dashboard
    assert_select ".stage__next[data-step='rejected'] a.stage__cta[href='#{link_projects_path}'] .next-step__label"
    assert_select ".stage__next .next-step__note a[href='#{ship_path(ship)}']", text: "See the rejected ship"
    assert_select ".ship-bar", 0
  end

  test "a ship sent and waiting, with no new hours: the dashboard is back to keep coding, never the ship" do
    project = make_project(@user)
    code(@user, @today - 3, 3600)
    ship = submit_ship(project)
    connect_hackatime(@user)
    v2_dashboard
    assert_select ".stage__next[data-step='wait']"
    assert_select "a[href='#{ship_path(ship)}']", 0
    assert_no_match(/View your ship|Your ship is in/, response.body)
    assert_select "h2#stage-title", text: /of coding until you can ship #{Regexp.escape(project.name)}/
  end

  test "a draft ship still says continue it" do
    project = make_project(@user)
    code(@user, @today - 3, 3600)
    connect_hackatime(@user)
    draft = Ships::Submit.call(project: project, submit: false, attributes: { description: "Cows" })
    v2_dashboard
    assert_select ".stage__next[data-step='continue'] a.stage__cta[href='#{edit_ship_path(draft)}']", text: /Continue your draft/
    assert_select "h2#stage-title", text: "You have a draft ship to finish."
  end

  test "Hackatime to reconnect: the reconnect step stands where the bar would, with a Ship button above it when one is due" do
    project = make_project(@user)
    connect_hackatime(@user, needs_reconnect: true, last_error_code: "unauthorized")
    v2_dashboard
    assert_select ".stage__next form[action='/auth/hackatime'] .next-step__label", text: "Reconnect Hackatime"
    assert_select ".ship-bar", 0, "nothing is syncing: a bar would look connected"
    code(@user, @today - 1, Dashboard::NextStep::LONG_WINDOW.to_i)
    get dashboard_path
    labels = css_select(".stage__next .next-step__label").map { |label| label.text.strip }
    assert_equal [ "Ship #{project.name}", "Reconnect Hackatime" ], labels, "the ship first, then reconnecting"
  end

  test "nothing else due and commits unseen: Connect GitHub opens the commit pop-up's own step, in the button's spot" do
    Rails.configuration.x.github.client_id = "test-client"
    coding(600)
    Flipper.enable(:dashboard_v2)
    sign_in_as @user
    result = Github::Result.new(status: :no_connection, commits: [], repo: nil)
    stub_method(Github::Commits, :since, ->(**) { result }) do
      stub_method(Github::Commits, :today, ->(**) { result }) { get dashboard_path }
    end
    assert_select ".stage__next[data-step='connect_github'] button.stage__cta[data-action='shop-item#open'][data-shop-item-dialog-param='commit-dialog'] .next-step__label", text: "Connect GitHub"
    assert_select "dialog#commit-dialog", 1
  end

  # Counts the asks of GitHub's commit lookups for the block's page loads.
  def github_asks
    Rails.configuration.x.github.client_id = "test-client"
    result = Github::Result.new(status: :ok, commits: [], repo: "octo/cat")
    asked = 0
    ask = ->(**) { asked += 1; result }
    stub_method(Github::Commits, :since, ask) { stub_method(Github::Commits, :today, ask) { yield } }
    asked
  end

  test "GitHub is not asked for its commits while Hackatime is not syncing (no bar is drawn)" do
    make_project(@user)
    code(@user, @today - 3, 3600)
    connect_hackatime(@user, needs_reconnect: true, last_error_code: "unauthorized")
    asked = github_asks { v2_dashboard }
    assert_select ".ship-bar", 0
    assert_equal 0, asked
  end

  test "GitHub is not asked for its commits for a ship that needs changes, and the bar's marks stay neutral" do
    project = make_project(@user)
    code(@user, @today - 3, 3600)
    ship = submit_ship(project)
    Ships::RequestChanges.call(ship: ship, reviewer: users(:new_user), todos: [ "The demo link does not open." ])
    connect_hackatime(@user)
    asked = github_asks { v2_dashboard }
    assert_select ".stage__next[data-step='fix'] .ship-bar", 1
    assert_select ".ship-mark.is-due", 0
    assert_equal 0, asked
  end

  test "GitHub is not asked for its commits for a rejected ship (no bar is drawn)" do
    project = make_project(@user)
    code(@user, @today - 3, 3600)
    ship = submit_ship(project)
    Ships::Reject.call(ship: ship, reviewer: users(:new_user), reason: "Not a real project.")
    connect_hackatime(@user)
    asked = github_asks { v2_dashboard }
    assert_select ".ship-bar", 0
    assert_equal 0, asked
  end

  # --- the whole page, with the strip, the chip and the bar on it ---

  test "the Hack Club name is written correctly on the v2 page" do
    fill_in_everything
    Features::NAMES.each { |name| Flipper.enable(name) }
    dashboard
    assert_no_match(/Hackclub|HackClub|\bhack club\b/, response.body)
  end

  test "every native progress element has a label, a text value and a description" do
    fill_in_everything
    Features::NAMES.each { |name| Flipper.enable(name) }
    dashboard
    css_select("progress").each do |bar|
      assert css_select("label[for='#{bar["id"]}']").any?, "progress ##{bar["id"]} has no label"
      assert_not bar.text.strip.empty?, "progress ##{bar["id"]} has no fallback text"
      assert bar["aria-describedby"].present?, "progress ##{bar["id"]} has nothing describing it"
    end
  end

  test "no inline styles or scripts, unique ids, and the tap targets are real buttons, with everything on" do
    fill_in_everything
    Features::NAMES.each { |name| Flipper.enable(name) }
    dashboard
    assert_select "[style]", 0
    assert_select "script:not([src]):not([type='application/json']):not([type='importmap']):not([nonce])", 0
    ids = css_select("[id]").map { |node| node["id"] }
    assert_equal [], ids.tally.select { |_id, count| count > 1 }.keys
    assert_select ".stage__week div[onclick], .stage__week [role=button], .stage__week a:not(.stage__prize)", 0, "the strip's days are buttons"
  end

  test "nobody else's data is on the v2 page: no other player's name, project, hours or coins" do
    other = build_user(created_on: @today - 30)
    other.update_columns(display_name: "Zed Zebra-Person", email: "zed.person@example.com", slack_id: "U0ZEDSLACK", prize_key: "tshirt", onboarded_at: Time.current, pace_minutes: 240)
    other_project = make_project(other, name: "Zed's Secret Plans", hackatime: "zed-hackatime")
    code(other, @today - 1, 7 * 3600 + 7 * 60, hackatime: "zed-hackatime")
    submit_ship(other_project, description: "Zed secret description")
    give_coins(other, 7_654_321)
    fill_in_everything
    v2_dashboard
    [ "Zed", "zed.person", "Secret Plans", "zed-hackatime", "7654321", "7,654,321", "7h 7m", "240 minutes" ].each { |secret| assert_not_includes response.body, secret }
    assert_select ".week__days li", minimum: 4
  end

  # --- the page ---

  test "no inline styles and no inline scripts (the CSP has none)" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    assert_select "[style]", 0
    assert_select "script:not([src]):not([type='application/json']):not([type='importmap']):not([nonce])", 0
  end

  test "every id on the page is unique" do
    fill_in_everything
    with_feature(:dashboard_v2) { dashboard }
    ids = css_select("[id]").map { |node| node["id"] }
    assert_equal [], ids.tally.select { |_id, count| count > 1 }.keys, "duplicate ids"
  end

  test "with every flag on the v2 page renders, with the tour in its place" do
    fill_in_everything
    Features::NAMES.each { |name| Flipper.enable(name) }
    assert_nothing_raised { dashboard }
    assert_select "section.stage.stage--v2", 1
    assert_select ".tour[data-controller='tour']", 1
    ids = css_select("[id]").map { |node| node["id"] }
    assert_equal [], ids.tally.select { |_id, count| count > 1 }.keys, "duplicate ids"
    assert_select "[style]", 0
  end

  test "the tour's first stop on the v2 page talks about the bar's marks, never about committing or shipping at the daily goal" do
    coding(600)
    Flipper.enable(:dashboard_tour)
    v2_dashboard
    stops = css_select(".tour [data-tour-target='step']")
    first = stops.first.text.squish
    assert_includes first, "Ship button shows at the end of the bar"
    assert_not_includes first, "daily goal"
    assert_not_includes first, "commit and ship"
    assert_equal ".stage__next", stops.first["data-tour-selector"]
  end

  # --- the ship pop-up and the parked Ship button ---

  def ship_presenter = Dashboard::Presenter.new(user: @user.reload)

  test "at the ship mark the pop-up is on the page, open by itself: the title, the project, the real warning, the two reward cards, the Ship link and Not now" do
    make_boss(hp: 100, hp_per_hour_milli: 10_000)
    project = coding(16_500) # 4h 35m
    v2_dashboard
    presenter = ship_presenter
    assert_select "dialog#ship-dialog[aria-labelledby='ship-dialog-title'][closedby=any]", 1
    assert_select "dialog#ship-dialog[data-controller='modal ship-prompt'][data-ship-prompt-key-value='ship-parked:#{project.id}:0']", 1
    assert_select "#ship-dialog h2#ship-dialog-title", text: "Time to ship"
    assert_select "#ship-dialog .ship-modal__big", text: "Send Space Farm to a reviewer."
    assert_select "#ship-dialog .ship-modal__sub b", text: "4 hours 35 minutes"
    assert_equal "Ship now, within 25m more coding.", presenter.ship_warning
    assert_select "#ship-dialog p#ship-dialog-warning", text: presenter.ship_warning
    coins = Dashboard::ShipEstimate.coins(presenter)
    assert_operator coins, :>, 30
    assert_select "#ship-dialog .ship-rewards li", 2
    assert_select "#ship-dialog li.ship-reward--coins b", text: "about #{coins}"
    assert_select "#ship-dialog li.ship-reward--coins small", text: "coins once approved"
    assert_select "#ship-dialog li.ship-reward--hp b", text: "about 45 HP" # 4.58 hours at 10 HP an hour, floored
    assert_select "#ship-dialog li.ship-reward--hp small", text: "off the boss when you ship"
    assert_select "#ship-dialog a.ship-cta[href='#{new_project_ship_path(project.id)}'][autofocus]", text: /Ship Space Farm/
    assert_select "#ship-dialog button.ship-modal__not-now[data-action='modal#close']", text: "Not now"
    assert_select "#ship-dialog button[aria-label='Close Time to ship'][data-action='modal#close']", 1
    assert_select "#ship-dialog [style]", 0
  end

  test "the coins are whole numbers and no dollar sign is anywhere in the pop-up" do
    coding(16_500)
    v2_dashboard
    dialog = css_select("#ship-dialog").first.text
    assert_no_match(/\$|\d\.\d/, dialog)
    assert_match(/about \d+/, dialog)
  end

  test "no pop-up below the ship mark" do
    coding(Dashboard::NextStep::LONG_WINDOW.to_i - 60)
    v2_dashboard
    assert_select "dialog#ship-dialog", 0
    assert_select ".ship-rewards", 0
    assert_select "[data-controller~='ship-prompt']", 0
    assert_select "#ship-spot", 0
  end

  test "the Ship button stands by the bar next to the pop-up (the parked state is the same button), and the pop-up waits its turn when the orders pop-up is asked for" do
    project = coding(16_500)
    v2_dashboard
    assert_select ".stage__next #ship-spot a.stage__cta[href='#{new_project_ship_path(project.id)}'] .next-step__label", text: "Ship Space Farm"
    assert_select "dialog#ship-dialog", 1
    get dashboard_path(orders: "1")
    assert_select "dialog#ship-dialog", 0
    assert_select "#ship-spot a.stage__cta", 1
  end

  test "a first ship says so: on this project, and the first ship's own warning" do
    coding(16_500)
    v2_dashboard
    assert_select "#ship-dialog .ship-modal__sub", text: "You have 4 hours 35 minutes of coding on this project."
    assert_select "#ship-dialog #ship-dialog-warning", text: "Ship now, within 25m more coding."
  end

  test "a later ship says since your last ship, with the full-rate warning, and the key follows the last ship" do
    project = make_project(@user)
    connect_hackatime(@user)
    @user.update_columns(pace_minutes: 60, prize_key: "tshirt")
    code(@user, @today - 6, 3600)
    ship = submit_ship(project)
    code(@user, @today - 1, 16_500)
    v2_dashboard
    assert_select "#ship-dialog .ship-modal__sub", text: "You have 4 hours 35 minutes of coding since your last ship."
    assert_select "#ship-dialog #ship-dialog-warning", text: /\AShip now, within 25m more coding to keep the full \d+ coins an hour\. Hours past \d+h earn less\.\z/
    assert_select "dialog#ship-dialog[data-ship-prompt-key-value='ship-parked:#{project.id}:#{ship.id}']", 1
  end

  test "past the warning hour the pop-up carries the loud warning" do
    coding(5 * 3600 + 600)
    v2_dashboard
    assert_select "#ship-dialog #ship-dialog-warning", text: /\AShip now! You've coded 5h 10m on this project\./
  end

  test "with no boss there is one reward card, the coins" do
    coding(16_500)
    v2_dashboard
    assert_select "#ship-dialog .ship-rewards.ship-rewards--one li", 1
    assert_select "#ship-dialog li.ship-reward--coins", 1
    assert_select "#ship-dialog li.ship-reward--hp", 0
  end

  test "the pop-up and the button stay off the page for a signed-in player with the flag off" do
    coding(16_500)
    dashboard
    assert_select "dialog#ship-dialog", 0
    assert_select "#ship-spot", 0
  end

  # --- the query budget (the old page's QUERY_BOUND holds with the flag on) ---

  QUERY_BOUND = 35 # the same bound as dashboard_test.rb: the v2 page gets no more than the page it replaces

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  # Everything the redesign's read-models answer (the calendar's weeks and strip, the chip, the bar, the ship prompt, the stage), asked of a presenter.
  def ask_every_read_model_on(presenter)
    presenter.calendar.weeks
    presenter.week_strip
    presenter.streak_chip
    presenter.ship_bar
    presenter.ship_prompt
    presenter.stage
    presenter.prize_plan&.chart
    presenter.prize_plan&.cards
    presenter.pace_chart&.lines
    presenter
  end

  # The queries the read-models add to a page that has the shared parts loaded.
  def read_model_queries(user)
    presenter = Dashboard::Presenter.new(user: user.reload)
    [ :today, :project, :coins, :prize_plan, :quick_streak, :boss, :dashboard_v2? ].each { |shared| presenter.public_send(shared) }
    count_queries { ask_every_read_model_on(presenter) }
  end

  test "flag on: the page stays within the old page's query bound, the day strip and the bar included" do
    fill_in_everything
    Flipper.enable(:dashboard_v2)
    sign_in_as @user
    get dashboard_path # warm anything lazy
    page = count_queries { get dashboard_path }
    assert_response :success
    assert_operator page, :<=, QUERY_BOUND, "the v2 page ran #{page} queries"
  end

  test "flag on: the read-models do not grow with days or ships" do
    fill_in_everything
    Flipper.enable(:dashboard_v2)
    baseline = read_model_queries(@user)
    (4..40).each { |back| add_hours(@user, @today - back, 900) }
    project = @user.active_project
    code(@user, @today, 1800)
    submit_ship(project)
    2.times { build_user(created_on: @today - 30).tap { |other| code(other, @today, 1800); submit_ship(make_project(other)) } }
    code(@user, @today, 3600)
    more = read_model_queries(@user)
    assert_operator more, :<=, baseline, "baseline #{baseline}, with more days and ships #{more}"
  end

  test "flag off: the old page asks for none of the new read-models" do
    fill_in_everything
    assert_not Features.enabled?(:dashboard_v2, @user)
    presenter = Dashboard::Presenter.new(user: @user)
    assert_nil presenter.calendar
    assert_nil presenter.week_strip
    assert_nil presenter.streak_chip
    assert_nil presenter.ship_bar
    assert_nil presenter.ship_prompt
    assert_not presenter.stage.cta == :connect_github
  end
end
