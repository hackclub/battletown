require "application_system_test_case"
require_relative "../support/shop_helper"

# The free sticker in a real browser: under 15 minutes of coding it is only a goal line; at 15 minutes the pop-up opens once, and "Claim it" in the
# pop-up itself (address chosen already) places the order. Set STICKER_SHOTS=<dir> to also save screenshots of both states at phone and desktop size.
class StickerClaimSystemTest < ApplicationSystemTestCase
  include ShopTestHelper

  SIZES = { "390x844" => [ 390, 844 ], "1280x900" => [ 1280, 900 ] }.freeze

  setup do
    @user = users(:onboarded)
    @user.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4, signed_up_on: Date.current - 30, created_at: Time.zone.parse(Shop::StickerUnlock.config.fetch(:unlock_from)) + 1.day)
    project = Project.create!(user: @user, name: "Space Farm", kind: "game")
    project.hackatime_links.create!(user_id: @user.id, hackatime_project: "space-farm", link_method: "manual")
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit dashboard_path
    click_button "Sign in"
    assert_no_button "Sign in", wait: 10
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def code!(seconds) = HourEntry.create!(user: @user, local_date: Hours::Days.today(@user), seconds: seconds, source: "manual", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8))

  def shoot(name)
    dir = ENV["STICKER_SHOTS"].presence or return
    FileUtils.mkdir_p(dir)
    SIZES.each do |size, (width, height)|
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: height, deviceScaleFactor: 1, mobile: width < 600)
      sleep 0.6
      page.execute_script("document.querySelector('.stage__sticker-goal')?.scrollIntoView({ block: 'end' })") # the goal line sits low in the band
      sleep 0.3
      page.save_screenshot(File.join(dir, "#{name}-#{size}.png"))
    end
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
  end

  test "under 15 minutes there is a goal line and no pop-up, and at 15 minutes the pop-up claims the sticker in one click" do
    code!(5 * 60)
    visit dashboard_path
    assert_selector ".stage__sticker-goal", text: "15 minutes of coding unlocks a free sticker."
    assert_no_selector "dialog.modal--sticker[open]", visible: :all
    shoot("before-5-min")

    code!(10 * 60)
    offer_addresses!(@user, "sticker")
    visit dashboard_path
    assert_selector "dialog.modal--sticker[open]", text: "Claim your free sticker"
    assert_no_selector ".stage__sticker-goal"
    assert_selector "dialog.modal--sticker select[name=address_id] option[selected]", visible: :all, wait: 10
    assert_no_selector "dialog.modal--sticker button[type=submit][disabled]"
    shoot("at-15-min")

    assert_difference -> { @user.orders.where(kind: "signup_sticker").count }, 1 do
      click_button "Claim it"
      assert_text "Sticker claimed", wait: 10
    end
    assert_current_path orders_path
    assert_equal "One Example Street", @user.orders.find_by!(kind: "signup_sticker").address.line_1
  end

  test "Not now puts the 15-minute pop-up away for the session" do
    code!(15 * 60)
    visit dashboard_path
    assert_selector "dialog.modal--sticker[open]"
    click_button "Not now"
    assert_no_selector "dialog.modal--sticker[open]"
    visit dashboard_path
    assert_no_selector "dialog.modal--sticker[open]"
  end
end
