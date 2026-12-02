require "application_system_test_case"

# Toasts (Notyf) in a real browser: they go away on their own, the cross dismisses one, (the site has no header, so nothing but the dashboard's own corner controls sits under one).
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
end
