require "application_system_test_case"

# Toasts (Notyf) in a real browser: they go away on their own, the cross dismisses one, and none stands over the header's controls.
# A signed-out visit to the dashboard is sent home with a "Sign up with Hack Club to continue." alert, which is a toast.
class ToastsSystemTest < ApplicationSystemTestCase
  def toast_count = page.evaluate_script("document.querySelectorAll('.notyf__toast:not(.notyf__toast--disappear)').length")

  test "an alert toast goes away by itself after about nine seconds, not before" do
    visit dashboard_path
    assert_selector ".notyf__toast", wait: 5
    sleep 6
    assert_equal 1, toast_count, "the alert is still up at about six seconds"
    sleep 5
    assert_no_selector ".notyf__toast", wait: 2
  end

  test "the cross dismisses a toast" do
    visit dashboard_path
    find(".notyf__dismiss-btn").click
    assert_no_selector ".notyf__toast", wait: 3
  end

  test "at a phone's width the toast stands below the header and never covers its controls" do
    page.driver.browser.manage.window.resize_to(390, 800)
    visit dashboard_path
    assert_selector ".notyf__toast", wait: 5
    sleep 0.5
    toast = page.evaluate_script("document.querySelector('.notyf__toast').getBoundingClientRect().top")
    header_bottom = page.evaluate_script("document.querySelector('.site-header, .stage') ? [...document.querySelectorAll('.site-header .btn, .site-header a, .site-header summary')].reduce((m, e) => Math.max(m, e.getBoundingClientRect().bottom), 0) : 0")
    assert_operator toast, :>=, header_bottom, "the toast (top #{toast}) covers the header's controls (bottom #{header_bottom})"
  end
end
