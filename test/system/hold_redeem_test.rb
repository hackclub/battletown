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
    visit dashboard_path
    click_button "Sign in"
    assert_no_button "Sign in", wait: 10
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
      button = find("dialog[open] .redeem__button")
      page.execute_script("window.__boom.starts = []; window.__boom.burstAt = null; document.querySelector('dialog[open] .redeem').dataset.holdRedeemTimeScaleValue = '1'")
      page.driver.browser.action.move_to(button.native).click_and_hold.perform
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
