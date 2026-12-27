require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/unshipped_hours_helper"

# /admin/overview/hours: every counted hour by stage, with real ships in each state (the numbers themselves are Hours::Stages' to test).
class AdminHoursSectionTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include UnshippedHoursHelper

  test "the hours section shows each stage's hours and share, and the cut under the split" do
    reviewer = users(:onboarded)
    @admin = reviewer
    approved = unshipped_project("shown-a", seconds: 3 * 3600)
    Ships::Approve.call(ship: submit_ship(approved), reviewer: reviewer, approved_seconds: 2 * 3600, reduction_reason: "Fewer hours")
    submit_ship(unshipped_project("shown-b", seconds: 3600))
    unshipped_project("shown-c", seconds: 3600)
    Ships::Reject.call(ship: submit_ship(unshipped_project("shown-d", seconds: 3600)), reviewer: reviewer, reason: "Not a real project")

    stages = Hours::Stages.call
    hours = ->(seconds) { ApplicationController.helpers.admin_hours(seconds) }
    assert_operator [ stages.approved, stages.pending, stages.unshipped, stages.deflated, stages.rejected ].min, :>=, 3600

    as_admin(@admin)
    get admin_overview_path(:hours)
    assert_response :success
    assert_select "dl.admin-stats div", text: /Approved\s*#{Regexp.escape(hours.call(stages.approved))}\s*\d+% · reviewed and approved/
    assert_select "dl.admin-stats div", text: /Pending\s*#{Regexp.escape(hours.call(stages.pending))}\s*\d+% · on a ship waiting for review/
    assert_select "dl.admin-stats div", text: /Unshipped\s*#{Regexp.escape(hours.call(stages.unshipped))}\s*\d+% · \d+ projects? ready to ship/
    assert_select "dl.admin-stats div", text: /Total counted\s*#{Regexp.escape(hours.call(stages.total))}/
    assert_select "svg.admin-split__svg rect.admin-split__part", 3
    assert_select ".admin-split__note", text: "cut in review: #{hours.call(stages.cut)} \u00B7 #{hours.call(stages.deflated)} deflated, #{hours.call(stages.rejected)} in rejected ships"
  end
end
