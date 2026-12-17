require "test_helper"
require_relative "../support/profiles_helper"
require_relative "../support/hackatime_helper"
require_relative "../support/ships_test_support"

# The Settings and "Your orders" pop-ups open at once because their frames are fetched in the background after the page has loaded (modal_controller.js,
# data-modal-preload-value). What that may cost and what it must never do: the two frame endpoints stay cheap (statement budgets that do not grow with
# the number of orders), stay private and uncached, answer only for the signed-in person, write nothing and count nothing when asked as a prefetch,
# and the list never loads an address. The page itself carries none of the content, and no other pop-up preloads. The real-browser behaviour (open with
# no request, a stale copy refetched) is in test/system/orders_modal_test.rb and settings_modal_test.rb.
class ModalPreloadTest < ActionDispatch::IntegrationTest
  include ProfilesHelper
  include HackatimeHelper
  include ShipsTestSupport

  PREFETCH = { "X-Sec-Purpose" => "prefetch" }.freeze
  SETTINGS = PREFETCH.merge("Turbo-Frame" => "settings").freeze
  ORDERS = PREFETCH.merge("Turbo-Frame" => "orders").freeze
  # A little above today's counts (users, flags, switches, Slack profile, catalogue; users, orders, choices, coins, catalogue), to catch an N+1 or a
  # new per-request read, not to forbid a small addition. Rack::Attack is off in tests, so these are the app's own statements.
  # Settings also reads the prize plan (Dashboard::PrizePlan) so the paces it offers are judged on the coins still missing: balance, active project,
  # daily results, today's hours and the day mark, five more statements, whatever the number of orders or days.
  # A player with a prize, an active project and a ship pays for the whole plan (the project's panel with its window and the last ship, the ship review time, the day
  # results and streak, today's hours and the day mark): measured at 16 statements, none per order or per day.
  BOUNDS = { settings: 13, settings_with_project: 19, orders: 7 }.freeze # settings: one more read for the held coins (coin_holds) and one for the GitHub card (github_connection)
  CONTROLLER = Rails.root.join("app/javascript/controllers/modal_controller.js")

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
  end

  teardown do
    stop_fake_hackatime
    reset_omniauth
  end

  def order_for(user, name: "T-shirt", status: "requested")
    order = Order.create!(user: user, prize_key: "tshirt", prize_name: name, coins: 50, kind: "purchase", idempotency_key: SecureRandom.hex(8))
    order.update_columns(status: "cancelled", cancelled_at: Time.current) if status == "cancelled"
    order.update_columns(status: "shipped", shipped_at: Time.current) if status == "shipped"
    order
  end

  def give_address(order)
    OrderAddress.create!(order: order, user: order.user, recipient_name: "Pat Example", line_1: "1 Example Street", city: "Exampleville", state: "EX",
                         postal_code: "00000", country: "US", phone_number: "+15555550123", hca_address_id: "addr_test")
  end

  def statements_during
    statements = []
    callback = lambda do |*, payload|
      next if payload[:name] == "SCHEMA" || payload[:cached] || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)

      statements << payload[:sql]
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    statements
  end

  # The test's one connection keeps its query cache from request to request, so it is emptied first: a statement reported as cached is then one the
  # same request already ran, as in production.
  def statements_for(path, headers)
    get path, headers: headers # the first request may read the schema; the bound is for an ordinary one
    ActiveRecord::Base.connection.clear_query_cache
    statements = statements_during { get path, headers: headers }
    assert_response :success
    statements
  end

  # --- the page ---

  test "only the Settings and Your orders pop-ups preload, from their own frame addresses, and the page holds none of their content" do
    order_for(@user, name: "Preloaded tee")
    sign_in_as @user
    [ dashboard_path, shop_path ].each do |path|
      get path
      assert_response :success
      assert_select "dialog.modal--settings[data-modal-preload-value=true][data-modal-src-value='#{settings_path}']", 1, path
      assert_select "dialog.modal--orders[data-modal-preload-value=true][data-modal-src-value='#{orders_path}']", 1, path
      assert_select "dialog[data-modal-preload-value]", 2, "no other pop-up preloads"
      assert_select "turbo-frame#settings[src], turbo-frame#orders[src]", 0, "nothing is fetched as part of the page"
      assert_select "turbo-frame#settings[loading], turbo-frame#orders[loading]", 0
      assert_select "dialog.modal--orders .shop-order, dialog.modal--settings #notifications", 0
      assert_not_includes response.body, "Preloaded tee"
    end
    Rails.root.glob("app/views/**/*.erb").each do |file|
      next if file.to_s.end_with?("settings/_dialog.html.erb", "orders/_dialog.html.erb")

      assert_not_includes file.read, "modal-preload", "#{file.relative_path_from(Rails.root)} must not opt into preloading"
    end
  end

  test "nobody signed out or still onboarding gets a pop-up to preload, and their frame requests are refused" do
    get root_path
    assert_select "dialog[data-modal-preload-value]", 0
    get settings_path, headers: SETTINGS
    assert_redirected_to root_path
    get orders_path, headers: ORDERS
    assert_redirected_to root_path
    sign_in_as @other
    get settings_path, headers: SETTINGS
    assert_redirected_to onboarding_path
    get orders_path, headers: ORDERS
    assert_redirected_to onboarding_path
  end

  # --- the two endpoints, asked as a preload ---

  test "the preloaded settings frame is private, uncached, within its budget, and writes nothing" do
    sign_in_as @user
    statements = statements_for(settings_path, SETTINGS)
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "turbo-frame#settings > turbo-frame#settings_notifications", 1
    assert_operator statements.size, :<=, BOUNDS[:settings], statements.join("\n")
    assert_empty statements.grep(/\A\s*(INSERT|UPDATE|DELETE)/i), "a preload must not write"
    assert_equal 1, statements.grep(/FROM "notification_preferences"/).size, "both channels (#{statements.join("; ")})' switches in one read"
  end

  test "the preloaded settings frame for a player with a prize, a project and a ship stays within its budget" do
    @user.update_columns(prize_key: "tshirt")
    project = make_project(@user)
    code(@user, Hours::Days.today(@user) - 1, 3600)
    submit_ship(project)
    sign_in_as @user
    one = statements_for(settings_path, SETTINGS)
    assert_operator one.size, :<=, BOUNDS[:settings_with_project], one.join("\n")
    assert_empty one.grep(/\A\s*(INSERT|UPDATE|DELETE)/i), "a preload must not write"
  end

  test "the preloaded orders frame is private, uncached, within its budget whatever the number of orders, and writes nothing" do
    order_for(@user)
    sign_in_as @user
    one = statements_for(orders_path, ORDERS)
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_operator one.size, :<=, BOUNDS[:orders], one.join("\n")
    assert_empty one.grep(/\A\s*(INSERT|UPDATE|DELETE)/i), "a preload must not write"

    5.times { |i| order_for(@user, status: %w[requested cancelled shipped][i % 3]) }
    many = statements_for(orders_path, ORDERS)
    assert_select ".shop-order", 6
    assert_equal one.size, many.size, "no statement per order:\n#{many.join("\n")}"
  end

  test "the list says whether there is an address from the orders query itself: no address row is loaded, encrypted or not" do
    give_address(order_for(@user, name: "Posted"))
    order_for(@user, name: "Hand delivered")
    sign_in_as @user
    statements = statements_for(orders_path, ORDERS)
    assert_select ".shop-note", text: /post it to the address you chose/, count: 1
    assert_select ".shop-note", text: /message you on Slack/, count: 1
    assert_empty statements.grep(/\A\s*SELECT .* FROM "order_addresses"/i), "the address table is only asked whether a row exists"
    assert_empty statements.grep(/recipient_name|line_1|phone_number|postal_code/), "no address column is read"
    assert_empty statements.grep(/tracking_number|idempotency_key/), "only the columns the list shows"
    assert_no_match(/Pat Example|Example Street|Exampleville|00000|\+1555/, response.body)
  end

  test "a preload of either frame answers only for the person signed in, and the next person's preload shows only theirs" do
    order_for(@user, name: "Veteran's hoodie")
    order_for(@other, name: "Newcomer's mug")
    @other.update_columns(onboarding_step: 6, onboarded_at: Time.current)
    sign_in_as @user
    get orders_path, headers: ORDERS
    assert_includes response.body, "Veteran&#39;s hoodie"
    assert_not_includes response.body, "Newcomer&#39;s mug"
    get settings_path, headers: SETTINGS
    assert_select "#profile_name[placeholder=?]", @user.fallback_name
    delete logout_path

    sign_in_as @other
    get orders_path, headers: ORDERS
    assert_includes response.body, "Newcomer&#39;s mug"
    assert_not_includes response.body, "Veteran&#39;s hoodie"
    get settings_path, headers: SETTINGS
    assert_select "#profile_name[placeholder=?]", @other.fallback_name
    assert_equal "no-store", response.headers["Cache-Control"]
  end

  # Every request here looks like a browser (a request with no user agent is a script and is never counted anyway), so the control page does count.
  test "a page view is counted, a preload is not, and neither is the same frame without the prefetch marker" do
    order_for(@user)
    sign_in_as @user
    counts = -> { { visits: AnalyticsVisit.count, events: AnalyticsEvent.count, days: AnalyticsSiteDay.count } }

    # (a) The control: a full page of the dashboard from a browser records the day of presence (and the visit it belongs to).
    AnalyticsSiteDay.delete_all
    get dashboard_path, headers: browser_headers
    assert_response :success
    assert_equal 1, AnalyticsSiteDay.where(user_id: @user.id).count, "a page view counts, so the requests below could count too"
    assert_operator AnalyticsVisit.count, :>=, 1

    # (b) The preload: a browser, the pop-up's Turbo Frame, and the prefetch marker. Nothing is written.
    AnalyticsSiteDay.delete_all
    before = counts.call
    get settings_path, headers: browser_headers(SETTINGS)
    assert_response :success
    get orders_path, headers: browser_headers(ORDERS)
    assert_response :success
    assert_equal before, counts.call, "a preload is not a visit, an event or a day of presence"

    # (c) The same frames without the marker (what a click sends): not counted either, because a Turbo Frame request is never a page navigation.
    get settings_path, headers: browser_headers("Turbo-Frame" => "settings")
    assert_response :success
    get orders_path, headers: browser_headers("Turbo-Frame" => "orders")
    assert_response :success
    assert_equal before, counts.call, "opening a pop-up is not a page view"

    # Both guards, each on its own, so changing either one fails here: the marker makes a request ignorable, the frame header makes it no navigation.
    request_with = ->(headers) { Analytics::RequestInfo.new(ActionDispatch::TestRequest.create(headers.transform_keys { |name| "HTTP_#{name.upcase.tr('-', '_')}" })) }
    preload = request_with.call(browser_headers(SETTINGS))
    assert preload.prefetch?
    assert preload.ignorable?
    assert_not preload.navigation?("settings")
    click = request_with.call(browser_headers("Turbo-Frame" => "orders"))
    assert_not click.ignorable?, "a browser's frame request is not a bot or a prefetch"
    assert_not click.navigation?("orders"), "a Turbo Frame request is never a page navigation"
    assert request_with.call(browser_headers).navigation?("dashboard"), "the control: a plain browser GET is a navigation"
  end

  # --- the controller (source-level: the real browser runs it in the system tests) ---

  test "the preload waits for the page's own load, then a pause and an idle moment, once per page view, and skips Save-Data and 2G" do
    js = CONTROLLER.read
    schedule = js[/^  schedulePreload\(\) \{.*?^  \}/m]
    assert schedule, "schedulePreload()"
    assert_includes schedule, %(if (document.readyState === "complete") later())
    assert_includes schedule, %(window.addEventListener("load", later, { once: true }))
    assert_match(/setTimeout\(idle, PRELOAD_DELAY\)/, schedule)
    assert_includes schedule, "requestIdleCallback"
    assert_match(/this\.preloadScheduled\) return/, schedule, "at most once per page view")
    assert_match(/data-turbo-preview/, schedule, "never from Turbo's preview of a cached page")
    assert_match(/if \(this\.preloadValue\) this\.schedulePreload\(\)/, js[/^  connect\(\) \{.*?^  \}/m])
    save = js[/^  saveData\(\) \{.*?^  \}/m]
    assert_match(/connection\.saveData/, save)
    assert_match(/2g/, save)
    intent = js[/^  intent\(event\) \{.*?^  \}/m]
    assert_match(/document\.readyState === "complete"/, intent, "reaching for the gear never fetches before the page's own load is over")
    delay = js[/PRELOAD_DELAY = (\d+)/, 1].to_i
    age = js[/PRELOAD_MAX_AGE = (\d+)/, 1].to_i
    assert_operator delay, :>=, 1000
    assert_operator age, :<=, 60_000, "a copy older than a minute is never shown"
  end

  test "the preload asks at low priority as a prefetch, only reads, and keeps its copy in the DOM, never in storage" do
    js = CONTROLLER.read
    mark = js[/^  markPreload\(event\) \{.*?^  \}/m]
    assert_includes mark, %(event.detail.fetchOptions.priority = "low")
    assert_includes mark, %(event.detail.fetchOptions.headers["X-Sec-Purpose"] = "prefetch")
    section = js[/^  \/\/ --- Preloading.*?^  \/\/ A click that lands on the <dialog> itself/m]
    assert section, "the preloading section of the controller"
    assert_no_match(/localStorage|sessionStorage|indexedDB|caches\.|(?<![A-Za-z])fetch\(/, section, "the copy is the frame's own DOM, fetched by Turbo")
    preload = js[/^  preload\(\) \{.*?^  \}/m]
    assert_match(/this\.element\.open/, preload)
    assert_match(/hasAttribute\("busy"\)/, preload, "never while a cancel is still on its way")
    assert_match(/a\[data-turbo-frame="\$\{this\.frameValue\}"\]/, preload, "nothing to preload without the menu item (no order yet)")
    assert_match(/this\.empty\(\) \/\/ an old copy goes first/, preload)
  end

  test "a click shows a fresh copy without asking Turbo again, and throws an old one away before loading as before" do
    js = CONTROLLER.read
    use = js[/^  usePreloaded\(event\) \{.*?^  \}/m]
    assert_match(/if \(state === "none"\) \{\n      if \(this\.preloadedAt \|\| this\.preloading\) this\.empty\(\)\n      return state\n    \}/, use)
    assert_match(/event\.preventDefault\(\)/, use)
    open = js[/^  open\(event\) \{.*?^  \}/m]
    assert_match(/const preloaded = this\.preloadValue && this\.usePreloaded\(event\)/, open, "only the opted-in pop-ups change")
    loaded = js[/^  loaded\(event\) \{.*?^  \}/m]
    assert_match(/if \(!this\.element\.open && !this\.stale\) return void \(this\.preloadedAt = Date\.now\(\)\)/, loaded,
                 "a closed pop-up keeps a preload, but never a cancel's answer (that one refreshes the page behind)")
    visit = js[/^  visit\(event\) \{.*?^  \}/m]
    assert_match(/if \(this\.preloading && !this\.element\.open\) return this\.preloadGaveUp\(\)/, visit, "a preload sent to sign in never moves the page")
    empty = js[/^  empty\(\) \{.*?^  \}/m]
    assert_match(/this\.preloading = null\n    this\.preloadedAt = null/, empty, "emptied (on close, before Turbo's cache) means no copy")
    shown = js[/^  pageShown\(event\) \{.*?^  \}/m]
    assert_match(/event\.persisted/, shown, "a page back from the back-forward cache does not trust its copy")
  end

  test "a failed preload is counted and not retried for a while, nor at all after a few, while a click still loads the frame" do
    js = CONTROLLER.read
    retry_after = js[/PRELOAD_RETRY_AFTER = (\d+)/, 1].to_i
    max_failures = js[/PRELOAD_MAX_FAILURES = (\d+)/, 1].to_i
    assert_operator retry_after, :>=, 30_000
    assert_includes 1..3, max_failures
    gave_up = js[/^  preloadGaveUp\(\) \{.*?^  \}/m]
    assert gave_up, "preloadGaveUp()"
    assert_match(/this\.empty\(\)\n    this\.preloadFailures = \(this\.preloadFailures \|\| 0\) \+ 1\n    this\.preloadFailedAt = Date\.now\(\)/, gave_up)
    assert_match(/this\.preloadGaveUp\(\)/, js[/^  preloadFailed\(event\) \{.*?^  \}/m], "a network error counts")
    assert_match(/this\.preloadGaveUp\(\)/, js[/^  visit\(event\) \{.*?^  \}/m], "an answer without the frame (an error page, a sign-in redirect) counts")
    answered = js[/^  preloadAnswered\(event\) \{.*?^  \}/m]
    assert_match(/this\.element\.open\) return\n    if \(response\.succeeded && !response\.redirected\) return\n    event\.preventDefault\(\)\n    this\.preloadGaveUp\(\)/, answered,
                 "an error or a redirect answering a preload is not handled by Turbo (no full page visit from the background) and counts as failed")
    preload = js[/^  preload\(\) \{.*?^  \}/m]
    assert_includes preload, "if (this.preloadFailures >= PRELOAD_MAX_FAILURES || Date.now() - (this.preloadFailedAt || 0) < PRELOAD_RETRY_AFTER) return"
    use = js[/^  usePreloaded\(event\) \{.*?^  \}/m]
    assert_no_match(/preloadFail/, use, "the click's own load never looks at the failures")
    assert_no_match(/preloadFail/, js[/^  open\(event\) \{.*?^  \}/m])
  end

  test "both preloading pop-ups wire the same actions, with no inline script or style" do
    order_for(@user)
    sign_in_as @user
    get dashboard_path
    %w[settings orders].each do |kind|
      dialog = css_select("dialog.modal--#{kind}").first
      actions = dialog["data-action"].split
      %w[click@document->modal#intent pointerover@document->modal#intent:passive turbo:before-fetch-request->modal#markPreload
         turbo:fetch-request-error->modal#preloadFailed turbo:before-fetch-response->modal#preloadAnswered turbo:before-prefetch@document->modal#skipPrefetch
         pageshow@window->modal#pageShown].each do |action|
        assert_includes actions, action, kind
      end
      assert_operator actions.index("click@document->modal#open"), :<, actions.index("click@document->modal#intent"), "the click opens before it counts as a reach"
    end
    assert_select "dialog.modal--settings [style], dialog.modal--orders [style], dialog script, dialog [onclick]", 0
  end
end
