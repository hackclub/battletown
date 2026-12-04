require "application_system_test_case"
require_relative "../support/shop_helper"

# "Your orders" as a pop-up in a real browser: opened from the gear menu on the dashboard, opened by itself from an old /shop/orders address, an order
# cancelled from inside it (the list is drawn again, the pop-up stays open), and closed with Escape or its close button. The markup and the controllers'
# answers are covered by test/integration/orders_modal_test.rb.
class OrdersModalSystemTest < ApplicationSystemTestCase
  include ShopTestHelper

  # Turbo's pausable request: every POST (a form submission) waits 1.5 seconds before it is sent.
  HOLD_FORM_SUBMISSIONS = <<~JS.freeze
    document.addEventListener("turbo:before-fetch-request", (event) => {
      if (event.detail.fetchOptions.method !== "POST") return
      event.preventDefault()
      setTimeout(() => event.detail.resume(), 1500)
    })
  JS

  setup do
    @user = users(:onboarded)
    verified!(@user)
    give_coins(@user, 80)
    @order = buy(@user, "keychain")
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    sign_in_through_alert
    page.execute_script("document.querySelectorAll('dialog[open]').forEach((dialog) => dialog.close())") # the welcome pop-ups open over it
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def gear = find("summary[aria-label='Settings and account menu']")

  def search = page.evaluate_script("window.location.search")

  def focused = page.evaluate_script("[document.activeElement.tagName, document.activeElement.className].join(' ')")

  # Focus moves after a render or an animation frame, so look for a moment rather than once.
  def assert_focus(pattern, message = nil)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    sleep 0.05 until focused.match?(pattern) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    assert_match pattern, focused, message
  end

  test "the gear's Your orders item opens the pop-up over the dashboard with the list, and Escape puts focus back on the gear" do
    gear.click
    click_link "Your orders"
    assert_selector "dialog.modal--orders[open] h2#orders-title", text: "Your orders"
    within("dialog.modal--orders") do
      assert_selector "#order-#{@order.id} .shop-status", text: "Requested"
      assert_selector "#order-#{@order.id} a", text: "See order"
    end
    assert_current_path dashboard_path

    page.driver.browser.action.send_keys(:escape).perform
    assert_no_selector "dialog.modal--orders[open]"
    assert_equal "SUMMARY", page.evaluate_script("document.activeElement.tagName")
  end

  test "an old /shop/orders address lands on the dashboard with the pop-up open, and closing it takes ?orders=1 out of the address" do
    visit "/shop/orders"
    assert_selector "dialog.modal--orders[open] #order-#{@order.id}"
    assert_equal "?orders=1", search
    find("dialog.modal--orders button[aria-label='Close your orders']").click
    assert_no_selector "dialog.modal--orders[open]"
    # The parameter goes in the dialog's close event (modal#closed), a task after dialog.close(): the dialog can be closed while the address still has it.
    assert_current_path dashboard_path # path and query: waits until ?orders=1 is gone
    assert_equal "", search
    assert_equal "SUMMARY", page.evaluate_script("document.activeElement.tagName"), "focus goes to the gear (the pop-up was not opened from it)"
    assert_selector "dialog.modal--orders turbo-frame#orders .modal__loading", visible: :all # emptied for the next open
  end

  test "cancelling an order from inside the pop-up refunds it, keeps the pop-up open with the message, and closing it shows the new balance behind" do
    before = Coins::Balance.total(@user)
    visit your_orders_path
    assert_selector ".stage__coins", text: before.to_s
    within("dialog.modal--orders[open]") do
      accept_confirm { click_button "Cancel order" }
      assert_selector ".orders-frame__result", text: "Order cancelled. Your coins are back."
      assert_selector "#order-#{@order.id} .shop-status", text: "Cancelled"
      assert_no_button "Cancel order"
    end
    assert_selector "dialog.modal--orders[open]"
    assert_predicate @order.reload, :cancelled?
    after = Coins::Balance.total(@user)
    assert_operator after, :>, before

    find("dialog.modal--orders button[aria-label='Close your orders']").click
    assert_no_selector "dialog.modal--orders[open]"
    assert_selector ".stage__coins", text: after.to_s # the page behind was refreshed in place
    assert_equal "", search, "the refresh keeps ?orders=1 out of the address, so the pop-up does not open again"
    assert_no_selector "dialog.modal--orders[open]"
    assert_focus(/\ASUMMARY /, "focus is back on the gear of the refreshed page")

    gear.click # the refreshed page's own copy (or a fresh fetch): never the list from before the cancel
    click_link "Your orders"
    within("dialog.modal--orders[open]") do
      assert_selector "#order-#{@order.id} .shop-status", text: "Cancelled"
      assert_no_button "Cancel order"
    end
  end

  # Counts the Turbo fetches made for the pop-up's frame from now on (the preload's and a click's alike).
  COUNT_FRAME_FETCHES = <<~JS.freeze
    window.ordersFrameFetches = 0
    document.addEventListener("turbo:before-fetch-request", (event) => { if (event.target.id === "orders") window.ordersFrameFetches++ })
  JS

  def preloaded!
    assert_selector "dialog.modal--orders:not([open]) turbo-frame#orders[complete] #order-#{@order.id}", visible: :all, wait: 10
  end

  test "the list is fetched in the background after the dashboard has loaded, so the pop-up opens with it and asks for nothing" do
    preloaded!
    started_after_load = page.evaluate_script(<<~JS)
      (() => {
        const load = performance.getEntriesByType("navigation")[0].loadEventEnd
        return performance.getEntriesByType("resource").filter((entry) => new URL(entry.name).pathname === "/shop/orders").map((entry) => entry.startTime >= load)
      })()
    JS
    assert_equal [ true ], started_after_load, "one background request, started after the page's load event"
    page.execute_script(COUNT_FRAME_FETCHES)

    gear.click
    click_link "Your orders"
    assert_selector "dialog.modal--orders[open] #order-#{@order.id} .shop-status", text: "Requested", wait: 0.5
    assert_equal 0, page.evaluate_script("window.ordersFrameFetches"), "the click shows the copy already there"
    page.driver.browser.action.send_keys(:escape).perform
    assert_no_selector "dialog.modal--orders[open]"
    assert_equal "SUMMARY", page.evaluate_script("document.activeElement.tagName")
    assert_selector "dialog.modal--orders turbo-frame#orders .modal__loading", visible: :all # closed means emptied, as before
  end

  test "a copy more than a minute old is never shown: an order cancelled elsewhere since then opens as Cancelled" do
    preloaded!
    Orders::Cancel.call(order: @order, by: @user, as: :buyer) # in another tab, say
    page.execute_script(<<~JS) # the copy is a minute and a bit old
      const dialog = document.querySelector("dialog.modal--orders")
      window.Stimulus.getControllerForElementAndIdentifier(dialog, "modal").preloadedAt = Date.now() - 61000
    JS
    gear.click
    click_link "Your orders"
    within("dialog.modal--orders[open]") do
      assert_selector "#order-#{@order.id} .shop-status", text: "Cancelled"
      assert_no_selector ".shop-status", text: "Requested"
    end
  end

  # Opens the list straight from the menu item with no pointer over the menu first (a keyboard or touch activation), so nothing refetches the copy
  # before the click: what the click does with the copy is all there is. Records what the order's line said at the click and every time it changed.
  OPEN_WITHOUT_POINTER = <<~JS.freeze
    (() => {
      const dialog = document.querySelector("dialog.modal--orders")
      const line = () => dialog.querySelector("#order-%<id>d .shop-status")
      window.ordersSeen = []
      new MutationObserver(() => { if (dialog.open && line()) window.ordersSeen.push(line().textContent.trim()) })
        .observe(dialog, { childList: true, subtree: true, characterData: true, attributes: true })
      document.querySelector("details.account-menu").open = true
      document.querySelector('a[data-turbo-frame="orders"]').click()
      window.ordersSeenAtClick = line() ? line().textContent.trim() : "placeholder"
    })()
  JS

  def age_copy!
    page.execute_script(<<~JS)
      const dialog = document.querySelector("dialog.modal--orders")
      window.Stimulus.getControllerForElementAndIdentifier(dialog, "modal").preloadedAt = Date.now() - 61000
    JS
  end

  def assert_only_fresh_list_shown
    within("dialog.modal--orders[open]") { assert_selector "#order-#{@order.id} .shop-status", text: "Cancelled" }
    assert_equal "placeholder", page.evaluate_script("window.ordersSeenAtClick"), "the old copy is gone at the click"
    assert_not_includes page.evaluate_script("window.ordersSeen"), "Requested", "the cancelled order never showed as active"
  end

  test "activated with no pointer first, a copy more than a minute old is thrown away at the click and only the fresh list shows" do
    preloaded!
    Orders::Cancel.call(order: @order, by: @user, as: :buyer) # in another tab, say
    age_copy!
    page.execute_script(format(OPEN_WITHOUT_POINTER, id: @order.id))
    assert_only_fresh_list_shown
  end

  test "a page brought back from the back-forward cache does not trust its copy: the click shows only the fresh list" do
    preloaded!
    Orders::Cancel.call(order: @order, by: @user, as: :buyer)
    page.execute_script(%(window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true }))))
    page.execute_script(format(OPEN_WITHOUT_POINTER, id: @order.id))
    assert_only_fresh_list_shown
  end

  test "a failed preload is not asked again each time the pointer crosses the menu, and a click still loads the list" do
    preloaded!
    # Every preload of the list (the request the controller marks as a prefetch) is sent to a port nothing listens on: the fetch itself fails, as on
    # a dropped connection, without any server involved.
    page.execute_script(<<~JS)
      window.brokenPreloads = 0
      document.addEventListener("turbo:before-fetch-request", (event) => {
        if (event.target.id !== "orders" || event.detail.fetchOptions.headers["X-Sec-Purpose"] !== "prefetch") return
        window.brokenPreloads++
        event.detail.url = new URL("http://127.0.0.1:9/preload-goes-nowhere")
      })
    JS
    age_copy!
    gear.hover # reaching for the gear refetches the old copy, and that fails
    failures = <<~JS
      (() => {
        const dialog = document.querySelector("dialog.modal--orders")
        const controller = dialog && window.Stimulus.getControllerForElementAndIdentifier(dialog, "modal")
        return controller ? (controller.preloadFailures || 0) : `no controller at ${window.location.href}`
      })()
    JS
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    sleep 0.1 until page.evaluate_script(failures) == 1 || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    assert_equal 1, page.evaluate_script(failures)
    assert_equal 1, page.evaluate_script("window.brokenPreloads")
    assert_current_path dashboard_path # the failure never moved the page

    3.times do
      find(".stage__coins").hover
      gear.hover
    end
    sleep 0.5
    assert_equal 1, page.evaluate_script("window.brokenPreloads"), "no new preload within the cool-down"

    gear.click
    click_link "Your orders"
    within("dialog.modal--orders[open]") { assert_selector "#order-#{@order.id} .shop-status", text: "Requested" }
    assert_equal 1, page.evaluate_script("window.brokenPreloads"), "the click's own load is not a preload"
  end

  # The error page here (Rails' own, in tests) asks Turbo for a full page visit (turbo-visit-control: reload): from a click that is what it does, but a
  # background preload must never take the player off the dashboard.
  test "a preload answered with an error page never moves the page, and counts as failed" do
    preloaded!
    page.execute_script(<<~JS)
      document.addEventListener("turbo:before-fetch-request", (event) => {
        if (event.target.id !== "orders" || event.detail.fetchOptions.headers["X-Sec-Purpose"] !== "prefetch") return
        event.detail.url = new URL("/no-such-page-for-the-preload", window.location.origin)
      })
    JS
    age_copy!
    gear.hover
    failures = %(window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("dialog.modal--orders"), "modal")?.preloadFailures || 0)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    sleep 0.1 until page.evaluate_script(failures) == 1 || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    assert_equal 1, page.evaluate_script(failures)
    sleep 0.5
    assert_current_path dashboard_path
    assert_no_text "Routing Error"
    assert_selector "dialog.modal--orders:not([open]) turbo-frame#orders .modal__loading", visible: :all
  end

  test "nothing is fetched in the background for someone signed out" do
    Capybara.reset_sessions!
    visit root_path
    sleep 4 # past the load event, the pause and an idle moment
    paths = page.evaluate_script(%(performance.getEntriesByType("resource").map((entry) => new URL(entry.name).pathname)))
    assert_empty paths.grep(%r{\A/(settings|shop/orders)}), "no frame of either pop-up"
    assert_no_selector "dialog[data-modal-preload-value]", visible: :all
  end

  test "a cancel that went through, then one that is refused, and closing still refreshes the balance behind" do
    second = buy(@user, "keychain")
    before = Coins::Balance.total(@user)
    visit your_orders_path
    assert_selector ".stage__coins", text: before.to_s
    within("dialog.modal--orders[open]") do
      within("#order-#{@order.id}") { accept_confirm { click_button "Cancel order" } }
      assert_selector ".orders-frame__result", text: "Order cancelled. Your coins are back."
      second.update_columns(status: "shipped", shipped_at: Time.current) # sent by the team while the list was open: the next cancel is refused
      within("#order-#{second.id}") { accept_confirm { click_button "Cancel order" } }
      assert_selector ".orders-frame__result.alert", text: /can't be cancelled/
      assert_no_selector "[data-modal-target=changed]", visible: :all
    end
    after = Coins::Balance.total(@user)
    assert_operator after, :>, before

    find("dialog.modal--orders button[aria-label='Close your orders']").click
    assert_no_selector "dialog.modal--orders[open]"
    assert_selector ".stage__coins", text: after.to_s # remembered from the first cancel, though the list no longer showed it
    assert_focus(/\ASUMMARY /)
  end

  test "closing the pop-up while a cancel is still on its way refreshes the balance behind when the answer arrives" do
    before = Coins::Balance.total(@user)
    visit your_orders_path
    assert_selector "dialog.modal--orders[open] #order-#{@order.id}"
    # Hold every form submission for a second and a half (Turbo's own pausable request), so the pop-up can be closed before the answer comes back.
    page.execute_script(HOLD_FORM_SUBMISSIONS)
    within("dialog.modal--orders[open] #order-#{@order.id}") { accept_confirm { click_button "Cancel order" } }
    find("dialog.modal--orders button[aria-label='Close your orders']").click
    assert_no_selector "dialog.modal--orders[open]"
    assert_selector ".stage__coins", text: before.to_s # nothing came back yet
    assert_selector ".stage__coins", text: (before + @order.coins).to_s, wait: 6
    assert_predicate @order.reload, :cancelled?
    assert_no_selector "dialog.modal--orders[open]"
    assert_selector "dialog.modal--orders turbo-frame#orders .modal__loading", visible: :all # the late answer did not stay in the closed pop-up
  end

  test "a redirect's message is shown at the top of the pop-up, not as a toast behind it" do
    unlock_sticker!(@user)
    Shop::ClaimSticker.call(user: @user)
    visit new_shop_sticker_path # already claimed: sent to the pop-up with "You already claimed your sticker."
    assert_selector "dialog.modal--orders[open] .orders-dialog__note", text: "You already claimed your sticker."
    assert_no_selector ".notyf__toast"
    assert_focus(/orders-dialog__note/, "the message takes focus when the pop-up opens")
    page.driver.browser.action.send_keys(:escape).perform
    assert_no_selector "dialog.modal--orders[open]"
    assert_no_selector ".orders-dialog__note", visible: :all
  end

  test "See order leaves the pop-up for the order's own page, whose Back link opens the pop-up again" do
    visit your_orders_path
    within("dialog.modal--orders[open]") { click_link "See order" }
    assert_current_path order_path(@order)
    assert_no_selector "dialog.modal--orders[open]"
    click_link "Back to your orders"
    assert_selector "dialog.modal--orders[open] #order-#{@order.id}"
  end
end
