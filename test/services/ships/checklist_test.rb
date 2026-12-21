require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"

# The AI check is the one severe check: a No on it moves the review bar to Reject (review_checklist_controller.js), and its fail line is the
# rejection reason the note carries after "Rejected:".
class Ships::ChecklistTest < ActiveSupport::TestCase
  include CoinsHelper
  include ShipsTestSupport

  setup do
    teen = users(:new_user)
    project = make_project(teen)
    code(teen, Date.new(2026, 11, 9), HOUR)
    @ship = submit_ship(project)
  end

  def checks = Ships::ReviewContext.new(@ship).checklist.index_by(&:key)

  test "the AI check is severe and its fail line is the rejection reason" do
    ai = checks.fetch("ai")
    assert ai.severe
    assert_equal Ships::Checklist::AI_REJECTION, ai.fail
    assert_match(/at most a third of a project can be made with AI/, ai.fail)
    assert_match(/free to ship a project you coded yourself/, ai.fail)
  end

  test "no other check is severe" do
    assert_equal %w[ai], checks.values.select(&:severe).map(&:key)
  end
end
