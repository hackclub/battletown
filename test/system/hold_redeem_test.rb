require "application_system_test_case"
require_relative "../support/shop_helper"

# Hold to redeem in the item pop-up, in a real browser: a full hold orders, an early release orders nothing, a posted item waits for its address
# and falls back to the order page with none. Real pointer and key presses (Selenium actions), with the charge time shortened through the controller's value.
class HoldRedeemSystemTest < ApplicationSystemTestCase
  include ShopTestHelper

  setup do
    @user = users(:onboarded)
    verified!(@user)
    @user.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4)
    give_coins(@user, 500)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    sign_in_through_alert
  end

  teardown do
    # the boom test resizes the window and overrides the viewport; later tests in the same browser expect the default 1400x1400
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    page.driver.browser.manage.window.resize_to(1400, 1400)
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def digital!
    ShopItem.find_by!(key: "tshirt").update!(requires_shipping: false)
    Prize.reload!
  end

  def open_popup
    find("a.shelf-item__open[data-shop-item-dialog-param='shop-item-tshirt-dialog']").click
    assert_selector "dialog[open] .redeem__button"
  end

  def tune(duration:, boom_delay: 80)
    page.execute_script("const r = document.querySelector('dialog[open] .redeem'); r.dataset.holdRedeemDurationValue = '#{duration}'; r.dataset.holdRedeemBoomDelayValue = '#{boom_delay}'")
  end

  def hold(seconds)
    button = find("dialog[open] .redeem__button")
    page.driver.browser.action.move_to(button.native).click_and_hold.pause(duration: seconds).release.perform
  end

  test "holding the button to full charge places the order and shows the order page" do
    digital!
    visit shop_path
    open_popup
    tune(duration: 300)
    assert_difference -> { @user.orders.count }, 1 do
      hold(1.0)
      assert_text "Order placed", wait: 10
    end
    assert_current_path %r{\A/shop/orders/\d+}
  end

  test "letting go early orders nothing and the charge drains back" do
    digital!
    visit shop_path
    open_popup
    tune(duration: 5000)
    hold(0.5)
    assert_selector "dialog[open] .redeem__button[style*='--hold: 0;']", wait: 5
    sleep 0.5
    assert_equal 0, @user.orders.count
    assert_current_path shop_path
  end

  test "a plain click does not order, and holding Space does" do
    digital!
    visit shop_path
    open_popup
    tune(duration: 300)
    find("dialog[open] .redeem__button").click
    sleep 1
    assert_equal 0, @user.orders.count
    key = ->(type) { page.execute_script("document.querySelector('dialog[open] .redeem__button')?.dispatchEvent(new KeyboardEvent('#{type}', { key: ' ', bubbles: true, cancelable: true }))") }
    key.call(:keydown) # held until it goes off, as Space is, and the page leaves before a keyup
    sleep 1
    assert_text "Order placed", wait: 10
    assert_equal 1, @user.orders.count
  end

  test "a posted item preselects the first address and sends it with the order" do
    visit shop_path
    key = find("#shop-redeem-tshirt input[name=idempotency_key]", visible: :all).value
    offer_addresses!(@user, key)
    open_popup
    assert_selector "dialog[open] select[name=address_id] option[selected]", visible: :all, wait: 10
    assert_no_selector "dialog[open] .redeem__button[disabled]"
    tune(duration: 300)
    hold(1.0)
    assert_text "Order placed", wait: 10
    assert_equal "One Example Street", @user.orders.last.address.line_1
  end

  test "a posted item with no address becomes a link to the order page" do
    visit shop_path
    open_popup
    assert_selector "dialog[open] #address-reauth", wait: 10
    assert_no_selector "dialog[open] .redeem__button[disabled]"
    find("dialog[open] .redeem__button").click
    assert_current_path shop_item_path("tshirt")
    assert_equal 0, @user.orders.count
  end
  # The free sticker's pop-up on the dashboard: the Armoury's button with no hold: one click goes off (the boom, the sound) and posts the sticker claim.
  def sticker_popup!(digital: false)
    if digital
      ShopItem.find_by!(key: "signup_sticker").update!(requires_shipping: false)
      Prize.reload!
    end
    unlock_sticker!(@user)
    open_dashboard_with_sticker_offer
    assert page.has_selector?("dialog#sticker-offer-dialog[open] .redeem__button", wait: 10),
           "pop-up not open: #{page.evaluate_script('JSON.stringify([Object.entries(sessionStorage), Array.from(document.querySelectorAll("dialog")).map((d) => [d.className, d.open])])')}"
  end

  # The offer is put away for the rest of a browser session once closed (modal_controller), and an earlier test in this browser may have closed it.
  def open_dashboard_with_sticker_offer
    page.execute_script("window.sessionStorage.clear()")
    visit dashboard_path
  end

  def tune_sticker(boom_delay: 80)
    page.execute_script("const r = document.querySelector('dialog#sticker-offer-dialog .redeem'); r.dataset.holdRedeemBoomDelayValue = '#{boom_delay}'")
  end

  def click_claim
    find("dialog#sticker-offer-dialog .redeem__button").click
  end

  test "one click on the digital sticker's Claim button goes off and claims it, and the dashboard shows the toast" do
    sticker_popup!(digital: true)
    assert_no_selector "dialog#sticker-offer-dialog .address-step"
    assert_equal "Claim", find("dialog#sticker-offer-dialog .redeem__label").text
    assert_no_selector "dialog#sticker-offer-dialog .redeem__hint", wait: 0 # no Hold hint (an empty one is not shown)
    tune_sticker(boom_delay: 600)
    assert_difference -> { @user.orders.where(kind: "signup_sticker").count }, 1 do
      click_claim
      assert_selector ".redeem-burst img.redeem-burst__gif", visible: :all, wait: 2 # the explosion plays on the click, before the post
      click_claim # a second press while it goes off posts nothing more
      page.driver.browser.action.send_keys(:enter).perform
      assert_text "Sticker claimed", wait: 10
    end
    assert_current_path dashboard_path
    assert_no_selector "dialog#sticker-offer-dialog"
  end

  test "a posted sticker shows the address step in the pop-up, waits for it, and claims with the first address on one click" do
    unlock_sticker!(@user)
    offer_addresses!(@user, "sticker")
    open_dashboard_with_sticker_offer
    assert_selector "dialog#sticker-offer-dialog[open] .address-step--compact"
    assert_selector "dialog#sticker-offer-dialog select[name=address_id] option[selected]", visible: :all, wait: 10
    assert_no_selector "dialog#sticker-offer-dialog .redeem__button[disabled]"
    click_claim
    assert_text "Sticker claimed", wait: 10
    assert_equal "One Example Street", @user.orders.find_by!(kind: "signup_sticker").address.line_1
  end

  test "a posted sticker with no address becomes a link to the sticker's own page" do
    sticker_popup!
    assert_selector "dialog#sticker-offer-dialog #address-reauth", wait: 10
    assert_no_selector "dialog#sticker-offer-dialog .redeem__button[disabled]"
    find("dialog#sticker-offer-dialog .redeem__button").click
    assert_current_path new_shop_sticker_path
    assert_equal 0, @user.orders.where(kind: "signup_sticker").count
  end

  test "the claim link under the gear opens the pop-up again after it was put away" do
    sticker_popup!(digital: true)
    click_button "Not now"
    assert_no_selector "dialog#sticker-offer-dialog[open]"
    find(".sticker-gate__claim", visible: :all).click
    assert_selector "dialog#sticker-offer-dialog[open] .redeem__button"
  end

  # Both sound files are fetched and decoded by the open pop-up's hold-redeem controller.
  SOUNDS_DECODED = <<~JS.freeze
    (() => {
      const controller = window.Stimulus.getControllerForElementAndIdentifier(document.querySelector("dialog[open] .redeem"), "hold-redeem")
      return Boolean(controller?.buffers?.charge && controller?.buffers?.explosion)
    })()
  JS

  # The boom: the explosion file starts at the moment the burst appears (a spy on AudioBufferSourceNode.start and a MutationObserver on the dialog), and the burst
  # is a screen-sized layer, so the explosion gif is not cut off by the pop-up. With SHOTS_DIR set it also saves frames (charge at 70%, then 50, 300 and 800 ms into the
  # boom) at a desktop and a phone size, to look at.
  test "the boom starts the explosion sound with the burst and the burst is not clipped" do
    digital!
    visit shop_path
    open_popup
    page.execute_script(<<~JS)
      window.__boom = { starts: [], burstAt: null }
      const start = AudioBufferSourceNode.prototype.start
      AudioBufferSourceNode.prototype.start = function (...args) { window.__boom.starts.push({ at: performance.now(), seconds: this.buffer && this.buffer.duration }); return start.apply(this, args) }
      new MutationObserver(() => { if (!window.__boom.burstAt && document.querySelector('.redeem-burst')) window.__boom.burstAt = performance.now() }).observe(document.querySelector('dialog[open]'), { childList: true })
    JS
    page.execute_script("const r = document.querySelector('dialog[open] .redeem'); r.dataset.holdRedeemDurationValue = '1500'; r.dataset.holdRedeemBoomDelayValue = '60000'")
    sizes = ENV["SHOTS_DIR"] ? { "1280x900" => [ 1280, 900 ], "390x844" => [ 390, 844 ] } : { "1400x1000" => [ 1400, 1000 ] }
    sizes.each do |label, (width, height)|
      page.driver.browser.manage.window.resize_to(width, height)
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: height, deviceScaleFactor: 1, mobile: false) # the window size is not the viewport size
      page.execute_script("window.__boom.starts = []; window.__boom.burstAt = null; document.querySelector('dialog[open] .redeem').dataset.holdRedeemTimeScaleValue = '1'")
      # The charge-up file starts on the press only if it is decoded by then (hold-redeem#soundStart), and it is fetched when the pointer comes near
      # (pointerenter): pressing in the same move left it undecoded on some CI runs ("the charge-up file started on the press", only the explosion's start).
      find("dialog[open] .redeem__button").hover
      wait_until("the sound files were never decoded", wait: 10) { page.evaluate_script(SOUNDS_DECODED) }
      # Found again inside Capybara's retrying block rather than held across the waits above, so a node that left the document is looked up afresh.
      page.document.synchronize { page.driver.browser.action.move_to(find("dialog[open] .redeem__button").native).click_and_hold.perform }
      sleep 1.05 # about 70% of the way
      shot("hold-70pct-#{label}")
      assert_selector "dialog[open] .redeem__button.is-fired", wait: 5
      assert_selector ".redeem-burst img.redeem-burst__gif", visible: :all, wait: 2
      [ 50, 300, 800 ].each do |ms| # frames this long after the burst appeared
        wait = ms - page.evaluate_script("performance.now() - window.__boom.burstAt")
        sleep(wait / 1000.0) if wait.positive?
        shot("explosion-#{ms}ms-#{label}")
      end
      boom = page.evaluate_script("window.__boom")
      files = boom["starts"].select { |entry| (entry["seconds"].to_f - 2.0666).abs < 0.05 } # the explosion file's buffer (2.07 s); the charge file is 2.0 s
      assert_equal 1, files.size, "the explosion file starts once: #{boom}"
      assert boom["starts"].any? { |entry| (entry["seconds"].to_f - 2.0).abs < 0.03 }, "the charge-up file started on the press: #{boom}"
      assert_operator (files.first["at"] - boom["burstAt"]).abs, :<, 150, "at the moment the burst appears: #{boom}"
      layer = page.evaluate_script("(() => { const r = document.querySelector('.redeem-burst').getBoundingClientRect(); return [r.left, r.top, r.width, r.height, document.documentElement.clientWidth, document.documentElement.clientHeight] })()")
      # the page's client area, give or take a scrollbar (CI's browser measured the layer 15 px narrower than the client width)
      assert layer[0] <= 0 && layer[1] <= 0 && layer[2] >= layer[4] - 20 && layer[3] >= layer[5] - 20, "the burst layer covers the whole screen: #{layer}"
      assert_selector ".redeem-burst img.redeem-burst__gif", visible: :all
      page.refresh
      open_popup
      page.execute_script("const r = document.querySelector('dialog[open] .redeem'); r.dataset.holdRedeemDurationValue = '1500'; r.dataset.holdRedeemBoomDelayValue = '60000'")
      page.execute_script("window.__boom = { starts: [], burstAt: null }; const s = AudioBufferSourceNode.prototype.start; AudioBufferSourceNode.prototype.start = function (...a) { window.__boom.starts.push({ at: performance.now(), seconds: this.buffer && this.buffer.duration }); return s.apply(this, a) }; new MutationObserver(() => { if (!window.__boom.burstAt && document.querySelector('.redeem-burst')) window.__boom.burstAt = performance.now() }).observe(document.querySelector('dialog[open]'), { childList: true })")
    end
    assert_equal 0, @user.orders.count
  end

  def shot(name)
    dir = ENV["SHOTS_DIR"]
    page.driver.browser.save_screenshot(File.join(dir, "#{name}.png")) if dir
  end
end
