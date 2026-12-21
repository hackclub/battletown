require "test_helper"
require "rake"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"

# Ops::Watchdog: a job on an old build, an overdue or killed or failing job, a job near its time limit, DMs over the daily limit, and that one problem
# alerts at most once a day.
class Ops::WatchdogTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper

  NOW = Time.utc(2026, 12, 21, 12, 0, 0)

  setup do
    admit_slack_ids("UADMIN1", "UADMIN2")
    @adapter = NotificationsHelper::FakeAdapter.new
    # Every scheduled job has a fresh run on the web's build, so each test starts clean and adds only its own fault.
    JobSchedule.jobs.each_key { |name| ran(name, at: NOW - 2.minutes) }
    OpsState.write(Ops::Revision::WEB_KEY, "newbuild", now: NOW - 3.hours)
  end

  teardown { restore_slack_ids }

  def ran(name, at:, seconds: 5, status: "ok", revision: "newbuild", finished: true)
    JobRun.create!(name: name, started_at: at, finished_at: finished ? at + seconds : nil, status: status, revision: revision, counts: {})
  end

  # A fresh healthy run of every job just before `now`, so only the fault a test adds is there.
  def refresh(now)
    JobSchedule.jobs.each_key { |name| ran(name, at: now - 1.minute) }
  end

  def problems(now: NOW) = Ops::Watchdog.call(now: now, adapter: @adapter)

  def keys(result) = result.problems.map(&:key)

  test "a healthy system has no problems and sends nothing" do
    result = problems

    assert_empty result.problems
    assert_equal 0, result.alerted
    assert_empty @adapter.calls
  end

  test "a job whose newest run is on an older build than the web for longer than its interval is stale" do
    ran("dms:decide", at: NOW - 1.minute, revision: "oldbuild")

    result = problems

    assert_equal [ "stale_build:dms:decide" ], keys(result)
    assert_match(/oldbuild/, result.problems.first.message)
    assert_match(/newbuild/, result.problems.first.message)
  end

  test "a job on another build is fine while the web has only just moved to its build" do
    OpsState.write(Ops::Revision::WEB_KEY, "newbuild", now: NOW - 10.minutes, force: true)
    ran("dms:decide", at: NOW - 1.minute, revision: "oldbuild")

    assert_empty problems.problems
  end

  test "an hourly job gets its whole interval on the new build before it counts as stale" do
    OpsState.write(Ops::Revision::WEB_KEY, "newbuild", now: NOW - 45.minutes, force: true)
    ran("game:settle", at: NOW - 1.minute, revision: "oldbuild")
    assert_empty problems.problems

    OpsState.write(Ops::Revision::WEB_KEY, "newbuild", now: NOW - 65.minutes, force: true)
    assert_equal [ "stale_build:game:settle" ], keys(problems)
  end

  test "a run from before revisions were recorded counts as an older build only if it started before the web's build" do
    JobRun.where(name: "dms:decide").delete_all
    ran("dms:decide", at: NOW - 4.hours, revision: nil)
    assert_includes keys(problems), "stale_build:dms:decide"

    JobRun.where(name: "dms:decide").delete_all
    ran("dms:decide", at: NOW - 1.minute, revision: nil)
    assert_empty problems.problems
  end

  test "no stale build is reported when the web has not said its revision" do
    OpsState.where(key: Ops::Revision::WEB_KEY).delete_all
    ran("dms:decide", at: NOW - 1.minute, revision: "oldbuild")

    assert_empty problems.problems
  end

  test "a job with no successful run for twice its interval is overdue" do
    JobRun.where(name: "notifications:dispatch").delete_all
    ran("notifications:dispatch", at: NOW - 11.minutes)

    result = problems

    assert_equal [ "overdue:notifications:dispatch" ], keys(result)
    assert_match(/overdue/, result.problems.first.message)
  end

  test "a run still marked running past its time limit is reported, but one inside the limit is not" do
    ran("hackatime:sync", at: NOW - 60.minutes, status: "running", finished: false)
    ran("game:settle", at: NOW - 10.minutes, status: "running", finished: false)

    result = problems

    assert_includes keys(result), "running_too_long:hackatime:sync"
    assert_not_includes keys(result), "running_too_long:game:settle"
    assert_match(/3000s/, result.problems.find { |problem| problem.key == "running_too_long:hackatime:sync" }.message)
  end

  test "a run still running past twice its limit is closed as killed, ending at start plus the limit, and the alert still goes out" do
    run = ran("hackatime:sync", at: NOW - 3.hours, status: "running", finished: false) # limit 3000s, so 6000s is 100 minutes

    result = problems

    assert_includes keys(result), "running_too_long:hackatime:sync"
    assert_equal 1, result.alerted
    assert_match(/running past its 3000s limit/, @adapter.calls.first[:text])
    run.reload
    assert_equal "failed", run.status
    assert_equal "KilledByOrchard", run.error_class
    assert_predicate run.error_reason, :present?
    assert_equal run.started_at + 3000, run.finished_at
  end

  test "a run left running by a replaced build is closed as killed by the deploy, without a running-too-long alert" do
    run = ran("game:settle", at: NOW - 10.minutes, status: "running", finished: false, revision: "oldbuild")

    result = problems

    assert_not_includes keys(result), "running_too_long:game:settle"
    run.reload
    assert_equal "failed", run.status
    assert_equal "KilledByDeploy", run.error_class
    assert_equal NOW, run.finished_at
  end

  test "a replaced run does not make the job count as failing" do
    ran("game:settle", at: NOW - 20.minutes, status: "running", finished: false, revision: "oldbuild")
    ran("game:settle", at: NOW - 15.minutes, status: "running", finished: false, revision: "oldbuild")
    ran("game:settle", at: NOW - 1.minute, status: "running", finished: false)

    assert_not_includes keys(problems), "failing:game:settle"
  end

  test "a run on another build is left alone in its first five minutes, and one with no revision or on the web's build is not touched" do
    young = ran("game:settle", at: NOW - 3.minutes, status: "running", finished: false, revision: "oldbuild")
    unknown = ran("game:settle", at: NOW - 10.minutes, status: "running", finished: false, revision: nil)
    current = ran("game:settle", at: NOW - 10.minutes, status: "running", finished: false)

    problems

    assert_equal %w[running running running], [ young, unknown, current ].map { |run| run.reload.status }
  end

  test "nothing is closed as replaced when the web has not said its revision" do
    OpsState.where(key: Ops::Revision::WEB_KEY).delete_all
    run = ran("game:settle", at: NOW - 10.minutes, status: "running", finished: false, revision: "oldbuild")

    problems

    assert_equal "running", run.reload.status
  end

  test "a run past its limit but inside twice the limit is reported and left running" do
    run = ran("hackatime:sync", at: NOW - 60.minutes, status: "running", finished: false)

    assert_includes keys(problems), "running_too_long:hackatime:sync"
    run.reload
    assert_equal "running", run.status
    assert_nil run.finished_at
    assert_nil run.error_class
  end

  test "the next run sees a closed killed run through the failing check, not running_too_long" do
    JobRun.where(name: "game:settle").delete_all
    ran("game:settle", at: NOW - 4.hours, status: "running", finished: false)
    ran("game:settle", at: NOW - 3.hours, status: "running", finished: false)
    problems

    later = problems(now: NOW + 1.minute)

    assert_not_includes keys(later), "running_too_long:game:settle"
    assert_includes keys(later), "failing:game:settle"
  end

  test "a job whose last two runs did not succeed is failing, and the message counts them" do
    JobRun.where(name: "hackatime:sync").delete_all
    ran("hackatime:sync", at: NOW - 4.hours)
    ran("hackatime:sync", at: NOW - 3.hours, status: "running", finished: false)
    ran("hackatime:sync", at: NOW - 2.hours, status: "running", finished: false)
    ran("hackatime:sync", at: NOW - 1.hour, status: "failed")

    result = problems
    failing = result.problems.find { |problem| problem.key == "failing:hackatime:sync" }

    assert failing
    assert_match(/3 runs in a row/, failing.message)
  end

  test "one failed run is not yet a failing job, and a run still in progress is skipped" do
    ran("dms:decide", at: NOW - 20.minutes, status: "failed")
    ran("game:settle", at: NOW - 10.minutes, status: "running", finished: false)
    ran("game:settle", at: NOW - 70.minutes, status: "failed")

    assert_not_includes keys(problems), "failing:dms:decide"
    assert_not_includes keys(problems), "failing:game:settle"
  end

  test "a recent successful run over 80 percent of the time limit is near its limit" do
    ran("hackatime:sync", at: NOW - 30.minutes, seconds: 2500)
    ran("game:settle", at: NOW - 30.minutes, seconds: 1000)

    result = problems

    assert_includes keys(result), "near_limit:hackatime:sync"
    assert_not_includes keys(result), "near_limit:game:settle"
    assert_match(/2500s of its 3000s/, result.problems.find { |problem| problem.key == "near_limit:hackatime:sync" }.message)
  end

  test "a job not in the time limit list gets the default limit" do
    assert_equal 900, Ops::Watchdog.timeout_for("admin:warm")
    ran("admin:warm", at: NOW - 30.minutes, seconds: 800)

    assert_includes keys(problems), "near_limit:admin:warm"
  end

  test "alerts go to every staff id as plain words, once a day per problem" do
    ran("dms:decide", at: NOW - 1.minute, revision: "oldbuild")

    first = problems
    assert_equal 1, first.alerted
    assert_equal %w[UADMIN1 UADMIN2], @adapter.calls.map { |call| call[:slack_id] }
    assert_match(/\ABattletown jobs: dms:decide/, @adapter.calls.first[:text])

    again_at = NOW + 10.minutes
    refresh(again_at)
    ran("dms:decide", at: again_at, revision: "oldbuild")
    again = problems(now: again_at)
    assert_equal 0, again.alerted
    assert_equal 2, @adapter.calls.size

    later_at = NOW + 25.hours
    refresh(later_at)
    ran("dms:decide", at: later_at, revision: "oldbuild")
    later = problems(now: later_at)
    assert_equal 1, later.alerted
    assert_equal 4, @adapter.calls.size
  end

  test "a problem is not remembered as sent when Slack refused every message, so the next run tries again" do
    ran("dms:decide", at: NOW - 1.minute, revision: "oldbuild")
    refusing = NotificationsHelper::FakeAdapter.new(Notifications::Slack::Result.failure("ratelimited", retryable: true))

    assert_equal 0, Ops::Watchdog.call(now: NOW, adapter: refusing).alerted
    assert_nil OpsState.read("alert:stale_build:dms:decide")
    assert_equal 1, Ops::Watchdog.call(now: NOW, adapter: @adapter).alerted
  end

  test "a job whose cron line may not exist yet or whose flag is off is not reported" do
    JobRun.where(name: "terra:pay_milestones").delete_all

    assert_empty problems.problems
  end

  test "DMs over the daily limit are counted per person and local day, with user ids and no names" do
    capped = create_dm(key: "cheer")
    ship_one = create_dm(key: "ship_reminder_dm")
    over_other = create_user
    over_ship = create_user
    fine = create_user
    stamp = NOW - 3.hours
    [ over_other, fine ].each { |user| DmSend.create!(user: user, dm_message: capped, subject_key: "a-#{user.id}", status: "sent", sent_at: stamp) }
    DmSend.create!(user: over_other, dm_message: capped, subject_key: "b", status: "sent", sent_at: stamp + 1.minute)
    3.times { |index| DmSend.create!(user: over_ship, dm_message: ship_one, subject_key: "s#{index}", status: "sent", sent_at: stamp + index.minutes) }
    2.times { |index| DmSend.create!(user: fine, dm_message: ship_one, subject_key: "t#{index}", status: "sent", sent_at: stamp + index.minutes) }

    result = problems
    dm = result.problems.find { |problem| problem.key == "dm_over_limit" }

    assert dm
    assert_includes dm.message, "1 person got more than 1 capped non-ship message"
    assert_includes dm.message, "user ids #{over_other.id}"
    assert_includes dm.message, "1 person got more than 2 ship messages"
    assert_includes dm.message, "user ids #{over_ship.id}"
    assert_equal 1, result.alerted
  end

  test "an intro, transactional message or a test send never counts against the limit" do
    intro = create_dm(key: Dms::Intro::KEY)
    user = create_user
    3.times { |index| DmSend.create!(user: user, dm_message: intro, subject_key: "i#{index}", status: "sent", sent_at: NOW - 2.hours) }
    cheer = create_dm(key: "cheer")
    2.times { |index| DmSend.create!(user: user, dm_message: cheer, subject_key: "c#{index}", status: "sent", sent_at: NOW - 2.hours, test: true) }
    DmSend.create!(user: user, dm_message: cheer, subject_key: "q", status: "queued", sent_at: nil)

    assert_empty problems.problems
  end

  test "old-system capped notifications count with engine DMs toward the one a day limit" do
    cheer = create_dm(key: "cheer")
    user = create_user
    DmSend.create!(user: user, dm_message: cheer, subject_key: "x", status: "sent", sent_at: NOW - 2.hours)
    Notification.create!(user: user, kind: "daily_reminder", status: "sent", scheduled_for: NOW - 1.hour, due_at: NOW - 1.hour, sent_at: NOW - 1.hour, idempotency_key: "wd-#{user.id}")

    assert_includes keys(problems), "dm_over_limit"
  end

  test "the local day is the person's own: two messages either side of their midnight are fine" do
    cheer = create_dm(key: "cheer")
    user = create_user(time_zone: "Auckland") # UTC+13 in December: 11:00 UTC is midnight local
    DmSend.create!(user: user, dm_message: cheer, subject_key: "x", status: "sent", sent_at: Time.utc(2026, 12, 21, 10, 30))
    DmSend.create!(user: user, dm_message: cheer, subject_key: "y", status: "sent", sent_at: Time.utc(2026, 12, 21, 11, 30))

    assert_empty problems.problems
  end

  test "ops:watchdog records its run and prints a one-line summary" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("ops:watchdog")
    Rake::Task["ops:watchdog"].reenable

    assert_output(/ops:watchdog problems=\d+ alerted=\d+/) { Rake::Task["ops:watchdog"].invoke }
    assert_equal "ok", JobRun.where(name: "ops:watchdog").order(:started_at).last.status
  end
end
