require "test_helper"

# The next-step slot's rules for commits and shipping (Dashboard::Stage), against a plain stand-in for the presenter.
class Dashboard::StageTest < ActiveSupport::TestCase
  Today = Struct.new(:seconds, :goal_minutes, :quick_met, :goal_met, keyword_init: true)
  Project = Struct.new(:name, :can_ship, :readiness, :ship, :window_seconds, keyword_init: true)
  Fake = Struct.new(:today, :project, :commit_progress, keyword_init: true) do
    def hackatime_project_to_link? = false
  end

  def stage(minutes:, goal:, can_ship: true, commits: 0, skipped: [], enabled: true, ship: nil, readiness: nil)
    today = Today.new(seconds: minutes * 60, goal_minutes: goal, quick_met: true, goal_met: minutes >= goal)
    project = Project.new(name: "Pocket Pets", can_ship: can_ship, readiness: readiness || (can_ship ? :ready : :too_few), ship: ship, window_seconds: 0)
    progress = Dashboard::CommitProgress.new(enabled: enabled, count: commits, skipped: skipped)
    Dashboard::Stage.for(Fake.new(today: today, project: project, commit_progress: progress))
  end

  test "a 2 hour goal at exactly one hour asks for a commit, not a ship" do
    view = stage(minutes: 60, goal: 120)
    assert_equal :commit, view.cta
    assert_equal "Time to commit", view.cta_label
  end

  test "before the first mark it is still the countdown" do
    view = stage(minutes: 59, goal: 120, can_ship: false)
    assert_equal :commit, view.phase
    refute_equal :commit, view.cta
  end

  test "a detected commit satisfies the mark and the countdown moves on" do
    view = stage(minutes: 60, goal: 120, commits: 1)
    assert_not_equal :commit, view.cta
    assert view.ticks.first.done
    refute view.ticks.last.done
  end

  test "skipping the mark satisfies it" do
    view = stage(minutes: 60, goal: 120, skipped: [ 1 ])
    assert_not_equal :commit, view.cta
    assert view.ticks.first.done
  end

  test "one commit does not cover the second mark on a 3 hour goal" do
    assert_equal :commit, stage(minutes: 120, goal: 180, commits: 1).cta
    assert_not_equal :commit, stage(minutes: 120, goal: 180, commits: 2).cta
    assert_not_equal :commit, stage(minutes: 120, goal: 180, commits: 1, skipped: [ 2 ]).cta
  end

  test "an earlier unsatisfied mark stays due when a later one is reached" do
    assert_equal :commit, stage(minutes: 120, goal: 180, commits: 0, skipped: [ 2 ]).cta
  end

  test "an hour goal has one commit and ship tick, commit first then ship" do
    view = stage(minutes: 60, goal: 60)
    assert_equal :commit, view.cta
    assert_equal "Commit and ship Pocket Pets", view.cta_label
    assert_equal [ :ship ], view.ticks.map(&:key)
    assert_equal "goal · commit + ship", view.ticks.first.label
    refute view.ticks.first.done
    after = stage(minutes: 60, goal: 60, commits: 1)
    assert_equal :ship, after.cta
    assert after.ticks.first.done
  end

  test "the goal is a commit mark too: a 2 hour goal needs two commits before ship" do
    assert_equal :commit, stage(minutes: 120, goal: 120, commits: 1).cta
    assert_equal "Commit and ship Pocket Pets", stage(minutes: 120, goal: 120, commits: 1).cta_label
    assert_equal :ship, stage(minutes: 120, goal: 120, commits: 2).cta
    assert_equal :ship, stage(minutes: 120, goal: 120, commits: 1, skipped: [ 2 ]).cta
    assert_equal "goal · commit + ship", stage(minutes: 120, goal: 120).ticks.last.label
  end

  test "a 90 minute goal counts as the second commit" do
    assert_equal "Time to commit", stage(minutes: 60, goal: 90).cta_label
    assert_equal :commit, stage(minutes: 90, goal: 90, commits: 1).cta
    assert_equal :ship, stage(minutes: 90, goal: 90, commits: 2).cta
  end

  test "marks below the goal read Time to commit" do
    assert_equal "Time to commit", stage(minutes: 120, goal: 180, commits: 1).cta_label
  end

  test "ship shows only once the daily goal is met" do
    view = stage(minutes: 90, goal: 120, commits: 1)
    assert_equal :wait, view.cta
    assert_equal :goal_ahead, view.phase
    assert_equal :ship, stage(minutes: 120, goal: 120, commits: 2).cta
  end

  test "a goal met with no shippable project keeps the prep wording" do
    assert_equal :commit, stage(minutes: 30, goal: 30, can_ship: false).cta
    assert_equal "Time to commit", stage(minutes: 30, goal: 30, can_ship: false).cta_label
    view = stage(minutes: 30, goal: 30, can_ship: false, commits: 1)
    assert_equal :ship_prep, view.phase
    assert_equal :wait, view.cta
  end

  test "a rejected ship outranks the commit row" do
    ship = Struct.new(:status, :reason).new("rejected", "no")
    assert_equal :fix, stage(minutes: 60, goal: 120, ship: ship).cta
  end

  test "with commit checking off nothing is due" do
    assert_equal :wait, stage(minutes: 60, goal: 120, enabled: false).cta
    assert_equal :ship, stage(minutes: 120, goal: 120, enabled: false).cta
  end
end
