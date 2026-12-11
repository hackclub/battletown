require "test_helper"

# Every branch of the next-step cascade, from plain numbers: no database, no HTTP.
class Dashboard::NextStepTest < ActiveSupport::TestCase
  H = 3600

  def step(readiness: :ready, ship_status: nil, window: 0, uncommitted: 0, goal: 3600, today: 0, linkable: false, **rest)
    Dashboard::NextStep.call(readiness: readiness, ship_status: ship_status, window_seconds: window, uncommitted_seconds: uncommitted,
                             goal_seconds: goal, today_seconds: today, linkable: linkable, **rest)
  end

  test "nothing linked is :link when Hackatime has a project to link, else :guide" do
    assert_equal :link, step(readiness: :no_link, linkable: true).step
    assert_equal :guide, step(readiness: :no_link, linkable: false).step
    assert_equal :guide, step(readiness: nil).step
    assert_equal :link, step(readiness: nil, linkable: true).step
  end

  test "linkable is only asked when nothing is linked" do
    asked = false
    step(readiness: :ready, ship_status: "rejected", linkable: -> { asked = true })
    assert_not asked
    assert_equal :link, step(readiness: :no_link, linkable: -> { true }).step
  end

  test "a rejected latest ship is :rejected, ahead of everything below" do
    assert_equal :rejected, step(ship_status: "rejected", window: 6 * H, uncommitted: 2 * H, today: 9 * H).step
  end

  test "a ship that needs changes is :fix" do
    assert_equal :fix, step(ship_status: "changes_needed", window: 6 * H, uncommitted: 2 * H, today: 9 * H).step
  end

  test "an open ship is :open_ship, ahead of the commit and ship steps" do
    assert_equal :open_ship, step(readiness: :ship_open, ship_status: "draft", window: 6 * H, uncommitted: 2 * H, today: 9 * H).step
  end

  test "a window over 4.5 hours is :commit_and_ship with uncommitted time, else :ship, even below the goal" do
    assert_equal :commit_and_ship, step(window: 4.5 * H + 1, uncommitted: 15 * 60).step
    assert_equal :ship, step(window: 4.5 * H + 1, uncommitted: 0).step
  end

  test "exactly 4.5 hours is not over the window" do
    assert_equal :keep_working, step(window: 4.5 * H).step
  end

  test "goal met with coding in the window is :commit_and_ship or :ship" do
    assert_equal :commit_and_ship, step(window: H, today: H, uncommitted: 20 * 60).step
    assert_equal :ship, step(window: H, today: H, uncommitted: 0).step
  end

  test "goal met with nothing in the window and nothing uncommitted is :done" do
    assert_equal :done, step(readiness: :no_hours, window: 0, today: H).step
  end

  test "goal met with nothing in the window but uncommitted time falls through to :commit when over an hour, else :keep_working" do
    assert_equal :commit, step(readiness: :no_hours, window: 0, today: H, uncommitted: 2 * H).step
    assert_equal :keep_working, step(readiness: :no_hours, window: 0, today: H, uncommitted: 30 * 60).step
  end

  test "below the goal, uncommitted time over an hour is :commit, an hour or less is :keep_working" do
    assert_equal :commit, step(window: 2 * H, today: 30 * 60, uncommitted: H + 1).step
    assert_equal :keep_working, step(window: 2 * H, today: 30 * 60, uncommitted: H).step
    assert_equal :keep_working, step.step
  end

  test "the result carries the numbers behind the step" do
    result = step(window: 2 * H, today: 1800, uncommitted: H + 1, goal: 3600)
    assert_equal [ 2 * H, H + 1, 3600, 1800 ], [ result.window_seconds, result.uncommitted_seconds, result.goal_seconds, result.today_seconds ]
    assert_not result.goal_met?
    assert result.commit_due?
    assert_not result.ship_due?
  end

  test "uncommitted time is only asked when a rule needs it" do
    asked = false
    result = step(ship_status: "changes_needed", uncommitted: -> { asked = true; 100 })
    assert_not asked
    assert_equal 0, result.uncommitted_seconds
    step(window: 5 * H, uncommitted: -> { asked = true; 100 })
    assert asked
  end

  test "an unknown commit time makes a commit-dependent step uncertain, and the rest certain" do
    assert_not step(window: 5 * H, commit_known: false).certain?
    assert_not step(commit_known: false).certain?
    assert step(window: 5 * H, commit_known: true).certain?
    assert step(ship_status: "rejected", commit_known: false).certain?
    assert step(readiness: :ship_open, commit_known: false).certain?
    assert step(readiness: :no_link, commit_known: false).certain?
  end
end

# The v2 mode (flag `dashboard_v2`): no commit step, no goal-met ship, the ship only at the mark. The default mode above is untouched, so the jobs read what they always did.
class Dashboard::NextStepV2Test < ActiveSupport::TestCase
  H = 3600

  def step(readiness: :ready, ship_status: nil, window: 0, uncommitted: 0, goal: 3600, today: 0, linkable: false, mode: :v2)
    Dashboard::NextStep.call(readiness: readiness, ship_status: ship_status, window_seconds: window, uncommitted_seconds: uncommitted,
                             goal_seconds: goal, today_seconds: today, linkable: linkable, mode: mode)
  end

  test "the first four rules are the same: link or guide, rejected, fix, open ship" do
    assert_equal :link, step(readiness: :no_link, linkable: true).step
    assert_equal :guide, step(readiness: nil).step
    assert_equal :rejected, step(ship_status: "rejected", window: 6 * H).step
    assert_equal :fix, step(ship_status: "changes_needed", window: 6 * H).step
    assert_equal :open_ship, step(readiness: :ship_open, ship_status: "draft", window: 6 * H).step
  end

  test "ship only from the ship mark, at it and over it, and never below it" do
    mark = Dashboard::NextStep::LONG_WINDOW
    assert_equal :keep_working, step(window: mark - 1).step
    assert_equal :ship, step(window: mark).step
    assert_equal :ship, step(window: mark + 1).step
  end

  test "a met goal does not ship, and nothing is done or commit: a long day with a short window keeps working" do
    assert_equal :keep_working, step(window: 90 * 60, today: 3 * H, goal: H, uncommitted: 2 * H).step
    assert_equal :keep_working, step(window: 0, today: 3 * H, goal: H).step
    assert_equal :keep_working, step(window: 30 * 60, uncommitted: 3 * H).step
  end

  test "the uncommitted time is never asked, so GitHub is never asked" do
    asked = false
    result = step(window: 5 * H, uncommitted: -> { asked = true; 100 })
    assert_not asked
    assert_equal :ship, result.step
    assert result.certain?
  end

  test "the default mode is unchanged: a met goal still ships and an hour of uncommitted time still commits" do
    assert_equal :ship, step(mode: :v1, window: 10 * 60, today: H, goal: H).step
    assert_equal :commit, step(mode: :v1, window: 10 * 60, uncommitted: 2 * H).step
    assert_equal :keep_working, step(window: 10 * 60, today: H, goal: H, mode: :v2).step
  end
end

# The loader a job uses: reads the database, never Hackatime.
class Dashboard::NextStepForUserTest < ActiveSupport::TestCase
  test "for_user answers :guide for a player with nothing linked, and makes no HTTP call" do
    user = users(:onboarded)
    user.projects.destroy_all
    result = Dashboard::NextStep.for_user(user, now: Time.utc(2026, 11, 14, 12))
    assert_equal :guide, result.step
    assert result.commit_known
    assert result.certain?
  end
end
