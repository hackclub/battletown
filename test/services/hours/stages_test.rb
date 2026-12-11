require "test_helper"
require_relative "../../support/unshipped_hours_helper"

# Hours::Stages: every counted hour in one stage (approved, pending, unshipped), and what a review cut.
class Hours::StagesTest < ActiveSupport::TestCase
  include UnshippedHoursHelper

  setup do
    @reviewer = users(:onboarded)
    @baseline = Hours::Stages.call
  end

  def stages = Hours::Stages.call

  # What this test added to the numbers that were already in the fixtures.
  def added(field) = stages.public_send(field) - @baseline.public_send(field)

  def approve(ship, seconds, **args) = Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: seconds, reduction_reason: ("Fewer hours" if seconds < ship.coded_seconds), **args)

  test "an approved ship is approved time, and what the reviewer cut is deflated" do
    ship = submit_ship(unshipped_project("approved", seconds: 3 * HOUR))
    approve(ship, 2 * HOUR)

    assert_equal [ 2 * HOUR, HOUR, 0, 0 ], %i[approved deflated pending unshipped].map { added(it) }
  end

  test "a ship waiting for review is pending, and what is coded after it is unshipped" do
    project = unshipped_project("waiting", seconds: 2 * HOUR)
    submit_ship(project)
    code(project.user, CODED_ON + 2, 90 * 60, hackatime: "pv-waiting")

    assert_equal [ 2 * HOUR, 90 * 60, 0 ], %i[pending unshipped approved].map { added(it) }
  end

  test "a ship sent back for changes gives its hours back: unshipped, not pending" do
    project = unshipped_project("changes", seconds: 2 * HOUR)
    Ships::RequestChanges.call(ship: submit_ship(project), reviewer: @reviewer, todos: [ Ships::Config.current.changes_needed_reasons.first ])

    assert_equal [ 0, 2 * HOUR ], %i[pending unshipped].map { added(it) }
  end

  test "a rejected ship keeps its hours: they are cut, never unshipped" do
    project = unshipped_project("rejected", seconds: 2 * HOUR)
    Ships::Reject.call(ship: submit_ship(project), reviewer: @reviewer, reason: "Not a real project")

    assert_equal [ 0, 0, 2 * HOUR ], %i[pending unshipped rejected].map { added(it) }
  end

  test "unshipped time on an archived project, an unlinked name, and a staff or simulated player is not counted" do
    unshipped_project("archived", seconds: 4 * HOUR).update_columns(status: "archived", active: false)
    unshipped_project("sim", seconds: 4 * HOUR, user: make_coder("sim", hca_uid: "sim!stages"))
    loose = make_project(make_coder("loose"), name: "Loose", hackatime: nil)
    code(loose.user, CODED_ON, 4 * HOUR, hackatime: "not-linked")

    assert_equal 0, added(:unshipped)
  end

  test "no second is counted twice: with ships in every state the stages and the cut add up to the ledger's linked time" do
    approved = unshipped_project("a", seconds: 3 * HOUR)
    approve(submit_ship(approved), 2 * HOUR)
    code(approved.user, CODED_ON + 3, HOUR, hackatime: "pv-a") # coded after the approved ship
    waiting = unshipped_project("b", seconds: 2 * HOUR)
    submit_ship(waiting)
    code(waiting.user, CODED_ON + 3, 30 * 60, hackatime: "pv-b")
    sent_back = unshipped_project("c", seconds: 2 * HOUR)
    Ships::RequestChanges.call(ship: submit_ship(sent_back), reviewer: @reviewer, todos: [ Ships::Config.current.changes_needed_reasons.first ])
    rejected = unshipped_project("d", seconds: 2 * HOUR)
    Ships::Reject.call(ship: submit_ship(rejected), reviewer: @reviewer, reason: "Not a real project")
    unshipped_project("e", seconds: 45 * 60)
    users = [ approved, waiting, sent_back, rejected ].map(&:user_id) + [ User.find_by(hca_uid: "ident!pve").id ]

    ledger = HourEntry.counted_toward_play.where(user_id: users).sum(:seconds)
    counted = stages
    sum = (counted.approved + counted.deflated + counted.pending + counted.rejected + counted.unshipped) - (@baseline.approved + @baseline.deflated + @baseline.pending + @baseline.rejected + @baseline.unshipped)

    assert_equal ledger, sum
    assert_equal counted.approved + counted.pending + counted.unshipped, counted.total
    assert_equal counted.deflated + counted.rejected, counted.cut
  end

  test "parity: the unshipped total is the sum of Ships::Window over every active linked project of a measured player, waiting ships included" do
    multi_owner = make_coder("multi")
    multi = make_project(multi_owner, name: "Multi", hackatime: "multi-a")
    multi.hackatime_links.create!(user_id: multi_owner.id, hackatime_project: "multi-b", link_method: "manual")
    code(multi_owner, CODED_ON, 2 * HOUR, hackatime: "multi-a")
    code(multi_owner, CODED_ON + 1, 2 * HOUR, hackatime: "multi-b")
    adjust(multi_owner, CODED_ON + 1, -2 * HOUR, hackatime: "multi-b")
    shipped = unshipped_project("shipped", seconds: 2 * HOUR)
    approve(submit_ship(shipped), 2 * HOUR)
    code(shipped.user, CODED_ON + 3, 2 * HOUR, hackatime: "pv-shipped")
    travel(1.minute) { code(shipped.user, CODED_ON, 20 * 60, hackatime: "pv-shipped") }
    waiting = unshipped_project("waiting", seconds: 2 * HOUR)
    submit_ship(waiting)
    code(waiting.user, CODED_ON + 2, HOUR, hackatime: "pv-waiting")
    unshipped_project("archived", seconds: 4 * HOUR).update_columns(status: "archived", active: false)

    expected = Project.includes(:user).where(status: "active").select { |project| project.hackatime_links.exists? && !Analytics::Exclusion.uid?(project.user.hca_uid) }
                      .sum { |project| Ships::Window.call(project).seconds }

    assert_operator expected, :>, 0
    assert_equal expected, stages.unshipped
  end

  test "for one project the unshipped total is exactly its Ships::Window" do
    User.where.not(id: nil).find_each { |user| user.projects.update_all(status: "archived", active: false) } # nobody else holds time
    project = unshipped_project("single", seconds: 2 * HOUR)
    approve(submit_ship(project), 2 * HOUR)
    code(project.user, CODED_ON + 2, 75 * 60, hackatime: "pv-single")

    assert_equal 75 * 60, Ships::Window.call(project).seconds
    assert_equal Ships::Window.call(project).seconds, stages.unshipped
  end
end
