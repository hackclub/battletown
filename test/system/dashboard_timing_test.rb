require "application_system_test_case"

# The dashboard's timing beacon in a real browser: one line for a full load, one for an in-site link.
class DashboardTimingSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:onboarded)
    @user.update_columns(guide_choice: "own", pace_minutes: 120)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    @log = StringIO.new
    @logger = ActionController::Base.logger
    ActionController::Base.logger = ActiveSupport::Logger.new(@log)
  end

  teardown do
    ActionController::Base.logger = @logger
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def lines = @log.string.lines(chomp: true).grep(/\Adashboard_timing/)

  test "a full load and an in-site link to the dashboard each report once" do
    sign_in_through_alert
    visit dashboard_path
    wait_until("no beacon for the full load: #{lines.inspect}", wait: 10) { lines.any? { |line| line.match?(/kind=load .*ttfb=\d+ dom=\d+ load=\d+ complete=\d+/) } }
    seen = lines.size

    page.execute_script(<<~JS, dashboard_path)
      const link = document.createElement("a")
      link.href = arguments[0]
      link.id = "timing-link"
      link.textContent = "again"
      link.style.cssText = "position:fixed;top:0;left:0;z-index:99999"
      document.body.append(link)
      link.click()
    JS
    wait_until("no beacon for the link: #{lines.inspect}", wait: 10) { lines.size > seen }
    assert_match(/\Adashboard_timing kind=turbo complete=\d+\z/, lines.last)
    assert_equal seen + 1, lines.size
  end
end
