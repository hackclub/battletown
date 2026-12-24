require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/bosses_helper"
require_relative "../support/ships_test_support"

# The calendar panel of the redesigned dashboard (flag `dashboard_v2`, app/views/dashboard/v2/_calendar): the markup the day strip's buttons open, its Monday-first
# weeks, the pace chart with its words, the pace choices and Change goal. The opening, Escape and focus are calendar_panel_controller.js's, which no test here runs.
class DashboardV2CalendarTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include BossesHelper
  include ShipsTestSupport

  NOW = Time.utc(2026, 12, 10, 12) # a Thursday; the program ends on Thursday 31 Dec
  TODAY = Date.new(2026, 12, 10)

  setup do
    travel_to NOW
    OmniAuth.config.test_mode = true
    @user = users(:onboarded) # T-shirt: 50 coins at 10 an hour, five hours
    @user.update_columns(created_at: (TODAY - 30).in_time_zone("UTC"), signed_up_on: TODAY - 30, pace_minutes: 60, prize_key: "tshirt")
    Flipper.enable(:dashboard_v2)
  end

  teardown do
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

  def cell(date) = css_select(".cal-grid td[data-date='#{date.iso8601}']").first

  def words(node) = node.at_css(".visually-hidden").text.squish

  # --- the markup ---

  test "the panel is on the stage, hidden, named by its title, and every day of the strip is wired to it" do
    dashboard
    assert_select "section.stage--v2[data-controller~='calendar-panel'] > .cal[hidden][data-calendar-panel-target=root]", 1
    assert_select ".cal > section#calendar-dialog.cal__panel[role=dialog][aria-labelledby=calendar-title][tabindex='-1'][data-calendar-panel-target=panel]", 1
    assert_select ".cal__panel:not([aria-modal])", 1, "it is a panel, not a modal pop-up: the strip stays in reach"
    assert_select "#calendar-title", text: /Your pace/
    assert_select ".cal__panel button[aria-label='Close your calendar'][data-action='calendar-panel#close']", 1
    assert_select ".cal__tail[aria-hidden=true]", 1
    assert_match(/focusin@document->calendar-panel#focusOutside/, css_select("section.stage--v2").first["data-action"], "Tab on past the panel closes it")
    assert_select ".cal-grid thead td", 0, "every column has a header, the week labels' too"
    assert_select ".cal-grid thead th[scope=col]", 8
    buttons = css_select(".week__days button.week-day__cell")
    assert_equal 7, buttons.size
    buttons.each do |button|
      assert_equal "calendar-dialog", button["aria-controls"]
      assert_equal "false", button["aria-expanded"]
      assert_equal "calendar-panel#toggle", button["data-action"]
      assert_equal "day", button["data-calendar-panel-target"]
    end
    assert_select "section.stage--v2[data-action~='keydown@document->calendar-panel#keydown'][data-action~='click@document->calendar-panel#clickOutside']", 1
    assert_select "#calendar-dialog .cal__foot", text: /Dates are estimates/
  end

  test "the boss controllers and the panel's share the stage's data-controller" do
    make_boss(hp: 100, hp_per_hour_milli: 1_000)
    dashboard
    assert_select "section.stage--v2[data-controller~='boss-fighters'][data-controller~='calendar-panel']", 1
  end

  test "the lead is plain words with soft numbers: about, around, and the pace they chose" do
    dashboard
    lead = css_select(".cal__lead").first.text.squish
    assert_match(/About 5 hours to go\z/, lead, "short: the badge says on track and the goal slider has the day")
    assert_select ".cal-prize .cal-prize__name", text: @user.goal.prize.name
    assert_select ".cal-prize progress#cal-prize-bar[max='50'][value]", 1
    assert_select ".cal-prize label[for=cal-prize-bar]", 1
    assert_no_match(/\$/, lead)
  end

  test "a pace that is too slow says what the plan uses instead, and in plain words" do
    travel_to Time.utc(2026, 12, 29, 12) # three days left (29, 30, 31): five hours needs two hours a day
    @user.update_columns(pace_minutes: 15)
    dashboard
    lead = css_select(".cal__lead").first.text.squish
    assert_match(/15 minutes a day won't make it by 31 Dec\. 2 hours a day is the least that does\./, lead)
    assert_select ".cal-badge--behind", text: /Behind/
  end

  test "the badge says how the chosen pace stands" do
    dashboard
    assert_select ".cal-badge--ok", text: /On track/
  end

  test "enough coins: the lead says so, with no chart, no choices and no badge to worry about" do
    give_coins(@user, 60)
    dashboard
    assert_match(/You have enough coins for the .+\./, css_select(".cal__lead").first.text)
    assert_select ".pace-chart", 0
    assert_select ".cal-goal", 0
    assert_select ".cal-badge", text: /Enough for it/
    assert_select ".cal__body--solo", 1
    assert_select ".cal-grid", 1
  end

  test "no prize chosen: the weeks still show, the lead asks for a prize, and there is no chart" do
    @user.update_columns(prize_key: nil)
    dashboard
    assert_match(/Pick a prize in the Armoury/, css_select(".cal__lead").first.text)
    assert_select ".pace-chart", 0
    assert_select ".cal-badge", 0
    assert_select ".cal-grid tbody tr", minimum: 1
  end

  # --- the weeks ---

  test "the weeks are a table, Monday first, a row for each week from this one to the end of the program" do
    dashboard
    assert_select "table.cal-grid caption.visually-hidden", text: /Monday to Sunday/
    assert_equal %w[Week Mon Tue Wed Thu Fri Sat Sun], css_select(".cal-grid thead th[scope=col]").map { |th| th.text.strip }
    rows = css_select(".cal-grid tbody tr")
    assert_equal 4, rows.size, "this week to the week the program ends (Thu 31 Dec)"
    rows.each do |row|
      days = row.css("td").map { |td| Date.iso8601(td["data-date"]) }
      assert_equal 7, days.size
      assert_predicate days.first, :monday?
      assert_equal days.first.step(days.first + 6).to_a, days, "seven days in a row"
    end
    assert_equal [ "This week", "Next week" ], css_select(".cal-grid tbody th[scope=row] b").map(&:text).first(2)
    assert_equal [ "This week Dec 7–13", "Next week Dec 14–20", "Dec 21–27" ], css_select(".cal-grid tbody th[scope=row]").map { |th| th.text.squish }.first(3)
    assert_equal Date.new(2026, 12, 7), Date.iso8601(rows.first.at_css("td")["data-date"])
  end

  test "today is marked in the grid, with its tag and aria-current" do
    add_hours(@user, TODAY, 1200)
    dashboard
    today = cell(TODAY)
    assert_includes today["class"], "cal-cell--today"
    assert_equal "date", today["aria-current"]
    assert_equal "today", today.at_css(".cal-cell__tag").text
    assert_equal "20m", today.at_css(".cal-cell__value").text
    assert_match(/Thursday 10 December: today, 20 minutes worked so far, goal not met yet/, words(today))
    assert_select ".cal-grid [aria-current=date]", 1
  end

  test "days before sign-up are blank: no date, no time, and the words say so" do
    @user.update_columns(signed_up_on: TODAY - 2, created_at: (TODAY - 2).in_time_zone("UTC"))
    dashboard
    blank = cell(Date.new(2026, 12, 7))
    assert_includes blank["class"], "cal-cell--blank"
    assert_nil blank.at_css(".cal-cell__value")
    assert_nil blank.at_css(".cal-cell__date")
    assert_match(/before you joined/, words(blank))
    assert_select ".cal-cell--blank", 1
    first_day = cell(Date.new(2026, 12, 8))
    assert_not_includes first_day["class"], "cal-cell--blank"
    assert_equal "0m", first_day.at_css(".cal-cell__value").text
  end

  test "a day that met its own goal carries the met hook and says so in words; one under goal does not" do
    add_hours(@user, TODAY - 1, 3700) # the goal is the prize's need: an hour
    add_hours(@user, TODAY - 2, 1800) # half of it, and a streak day
    dashboard
    met = cell(TODAY - 1)
    assert_includes met["class"], "cal-cell--met"
    assert_equal "1h 1m", met.at_css(".cal-cell__value").text
    assert_match(/1 hour 1 minute worked, goal met, streak day\./, words(met))
    assert_not_nil met.at_css("svg.cal-cell__flame")
    under = cell(TODAY - 2)
    assert_not_includes under["class"], "cal-cell--met"
    assert_equal "30m", under.at_css(".cal-cell__value").text
    assert_match(/30 minutes worked, under goal, streak day\./, words(under))
    assert_select ".cal-cell--met", 1
  end

  test "future days show what is needed, following Pace::Needed: the chosen pace when it reaches, the lowest that does when it does not" do
    dashboard
    assert_equal "1h", cell(TODAY + 1).at_css(".cal-cell__value").text
    assert_match(/about 1 hour needed\./, words(cell(TODAY + 1)))
    assert_includes cell(TODAY + 1)["class"], "cal-cell--future"

    travel_to Time.utc(2026, 12, 29, 12) # three days left: five hours at 15 minutes cannot; 2 hours is the lowest on the grid that can
    @user.update_columns(pace_minutes: 15)
    needed = Pace::Needed.call(seconds_left: 5 * 3600, chosen_minutes: 15, today: Date.new(2026, 12, 29))
    assert_equal [ :raised, 120 ], [ needed.state, needed.minutes ]
    get dashboard_path
    assert_equal "2h", cell(Date.new(2026, 12, 30)).at_css(".cal-cell__value").text
    assert_equal "0m", cell(Date.new(2026, 12, 29)).at_css(".cal-cell__value").text, "today's cell shows the time worked so far"
    prize_day = cell(needed.eta_date)
    assert_equal Date.new(2026, 12, 31), needed.eta_date
    assert_includes prize_day["class"], "cal-cell--prize-day"
    assert_match(/your prize lands around this day/, words(prize_day))
    assert_select ".cal-cell--prize-day img.cal-cell__prize, .cal-cell--prize-day .cal-cell__emoji", 1
  end

  test "after the prize day is done, and after the program's last day is empty" do
    @user.update_columns(pace_minutes: 300) # five hours in a day: it lands today, which is today's cell, and the days after are done
    dashboard
    assert_includes cell(TODAY)["class"], "cal-cell--today"
    assert_includes cell(TODAY + 1)["class"], "cal-cell--after"
    assert_equal "done", cell(TODAY + 1).at_css(".cal-cell__value").text
    assert_match(/done, nothing more needed/, words(cell(TODAY + 1)))

    @user.update_columns(prize_key: "mechanical_keyboard") # 30 hours with two days left: nothing on the grid gets there, so no day carries it
    travel_to Time.utc(2026, 12, 30, 12)
    get dashboard_path
    assert_select ".cal-cell--prize-day", 0
    assert_match(/About \d+ hours to go Even 5 hours a day lands after the program ends on 31 Dec\./, css_select(".cal__lead").first.text.squish)
    assert_includes cell(Date.new(2027, 1, 1))["class"], "cal-cell--off-program"
    assert_nil cell(Date.new(2027, 1, 1)).at_css(".cal-cell__value")
    assert_match(/after the program/, words(cell(Date.new(2027, 1, 1))))
  end

  # --- the chart and its words ---

  test "the pace chart is an svg with attributes only and the same picture in words next to it" do
    give_coins(@user, 20)
    dashboard
    assert_select "figure.pace-chart figcaption", text: "Coins to your prize"
    assert_select "figure.pace-chart svg.pace-chart__svg[aria-hidden=true][viewBox]", 1
    assert_select "figure.pace-chart svg [style]", 0
    plan = Dashboard::Presenter.new(user: @user.reload).prize_plan
    assert_select "svg path.pace-chart__line", plan.cards.size, "a line for each pace on offer"
    assert_select "svg path.pace-chart__line--goal", 1
    words = css_select("ul.pace-chart__words.visually-hidden li").map { |li| li.text.squish }
    assert_equal "You started today at about #{plan.chart.start_coins} coins. The #{@user.goal.prize.name} costs 50 coins.", words.first
    assert_equal plan.cards.size + 1, words.size
    assert_includes words.join(" "), "At 1 hour a day you get it around"
    assert_match(/around \d+ Dec\.\z/, words.second)
    assert_select "svg text", text: /coins at today's start/
  end

  test "a pace too slow is never drawn: no dashed red line, no sentence about not making it" do
    travel_to Time.utc(2026, 12, 29, 12)
    dashboard
    assert_select "svg path.pace-chart__line--slow", 0
    assert_select "ul.pace-chart__words li", text: /would not get it/, count: 0
    assert_select "svg path.pace-chart__line--goal", 1
  end

  test "no chart when nothing is left to earn" do
    give_coins(@user, 60)
    dashboard
    assert_select ".pace-chart", 0
  end

  # --- the goal slider ---

  test "the goal is a slider with a stop for each pace that gets the prize, and no pace that cannot is offered" do
    travel_to Time.utc(2026, 12, 25, 12) # seven days left: 45 minutes a day is the lowest that gets five hours
    dashboard
    stops = css_select(".cal-goal .ob-slider__stop").map { |stop| stop["data-minutes"].to_i }
    assert_equal [ 45, 60, 90, 120, 180, 240, 300 ], stops
    assert_select ".cal-goal input[type=range]#cal_pace_minutes[min='0'][max='6'][value='1']", 1, "it starts on their own pace (an hour)"
    assert_select ".cal-goal form[action='/onboarding/schedule'][method=post] input[name=_method][value=patch]", 1
    assert_select ".cal-goal input[name='user[pace_minutes]'][value='60']", 1
    assert_select ".cal-goal button, .cal-goal input[type=submit]", 0, "no Save button: it saves by itself"
    assert_select ".cal-goal form[data-controller=goal-autosave][data-action*='change->goal-autosave#queue']", 1
    assert_select ".cal-goal .ob-slider__stop[data-minutes='45'] .ob-slider__label", text: "45m"
    assert_select ".cal-goal .ob-slider__stop[data-minutes='90'] .ob-slider__label", text: "1h 30m", count: 1
    assert_select ".cal-goal .ob-slider__lands", text: /\AYou'll get your .+ on Tue 29 Dec\z/
    assert_select ".cal-goal .cal-goal__date", text: "Tue 29 Dec", count: 1, message: "the readout starts on their own pace's day"
    assert_select ".cal-goal .ob-slider__stop[data-minutes='45'][data-finish='Thu 31 Dec']", 1
  end

  test "a pace that does not get the prize is not the slider's start: it starts on the lowest that does" do
    travel_to Time.utc(2026, 12, 25, 12)
    @user.update_columns(pace_minutes: 15)
    dashboard
    assert_select ".cal-goal input[type=range][value='0']", 1
    assert_select ".cal-goal input[name='user[pace_minutes]'][value='45']", 1
  end

  test "there is no Change goal link or pop-up on the new dashboard, and no pace card" do
    dashboard
    assert_select ".cal-change, .pace-card, .cal-paces, #pace-dialog", 0
    assert_select "a", text: "Change goal", count: 0
    ids = css_select("[id]").map { |node| node["id"] }
    assert_equal [], ids.tally.select { |_id, count| count > 1 }.keys
  end

  test "no slider when only one pace gets the prize, or when nothing is left to earn" do
    travel_to Time.utc(2026, 12, 31, 12)
    dashboard
    assert_select ".cal-goal", 0
    travel_back
    give_coins(@user, 60)
    dashboard
    assert_select ".cal-goal", 0
  end

  test "flag off: the old page's Change goal pop-up is untouched and there is no panel" do
    Flipper.disable(:dashboard_v2)
    dashboard
    assert_select ".cal, #calendar-dialog, .cal-grid, .cal-goal", 0
  end

  # --- CSP, privacy and the query budget ---

  test "no inline style or script anywhere on the page, the panel included, with everything on" do
    add_hours(@user, TODAY - 1, 3700)
    Features::NAMES.each { |name| Flipper.enable(name) }
    dashboard
    assert_select ".cal", 1
    assert_select "[style]", 0
    assert_select "script:not([src]):not([type='application/json']):not([type='importmap']):not([nonce])", 0
    assert_not_includes response.body, "Hackclub"
  end

  test "the panel holds only the player's own days: nobody else's hours or name" do
    other = build_user(created_on: TODAY - 30)
    other.update_columns(display_name: "Zed Zebra-Person", prize_key: "tshirt", onboarded_at: Time.current)
    add_hours(other, TODAY - 1, 7 * 3600 + 7 * 60)
    dashboard
    assert_not_includes response.body, "Zed"
    assert_equal "0m", cell(TODAY - 1).at_css(".cal-cell__value").text
  end

  QUERY_BOUND = 35 # dashboard_test.rb's and dashboard_v2_test.rb's: the page, the panel in it, runs no more

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  test "the page with the panel stays within the query bound, and the panel adds none that grow with weeks or days" do
    sign_in_as @user
    get dashboard_path # warm anything lazy
    baseline = count_queries { get dashboard_path }
    assert_select ".cal-grid", 1
    assert_operator baseline, :<=, QUERY_BOUND, "the v2 page ran #{baseline} queries"
    (3..80).each { |back| add_hours(@user, TODAY - back, 900) }
    travel_to Time.utc(2026, 12, 20, 12) # more weeks are drawn from further on
    get dashboard_path
    more = count_queries { get dashboard_path }
    assert_operator more, :<=, baseline + 3, "baseline #{baseline}, with more days and weeks #{more}"
  end
end
