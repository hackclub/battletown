require "test_helper"
require "rake"

class Nps::ConfigStagedTest < ActiveSupport::TestCase
  test "the staged settings are the plan's: 2 hours on 2 dates, 5 hours, a 7-day gap and the last 4 days" do
    config = Nps::Config.current
    assert_equal [ 7200, 2, 18_000, 7, 4 ], [ config.played_seconds, config.played_dates, config.stuck_seconds, config.gap_days, config.closing_days ]
    assert_equal 7 * 86_400, config.gap
  end

  test "a missing or zero staged value is refused with the key named, and the original settings are still there" do
    raw = Rails.application.config_for(:game).fetch(:nps)
    assert_raises(KeyError) { Nps::Config.from_hash(raw.except(:gap_days)) }
    assert_match(/closing_days/, assert_raises(ArgumentError) { Nps::Config.from_hash(raw.merge(closing_days: 0)) }.message)
    assert_equal 3, Nps::Config.current.interval_days
  end

  test "the daily job is on the schedule and wrapped in a job run, and nps:open_closing prints counts only" do
    assert_includes YAML.load_file(Rails.root.join("config/job_schedule.yml")).fetch("jobs").keys, "nps:open_closing"
    Rails.application.load_tasks unless Rake::Task.task_defined?("nps:open_closing")
    task = Rake::Task["nps:open_closing"]
    task.reenable
    out, = capture_io { task.invoke }
    assert_match(/\Anps:open_closing opened=\d+ expired=\d+\n\z/, out)
    assert_equal "ok", JobRun.where(name: "nps:open_closing").order(:id).last.status
  end
end
