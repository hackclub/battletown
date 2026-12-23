require "test_helper"

# ScheduledTaskJob and config/recurring.yml: the scheduled rake tasks run through Solid Queue inside Puma (when SOLID_QUEUE_IN_PUMA=1).
class ScheduledTaskJobTest < ActiveSupport::TestCase
  RECURRING = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production")

  setup do
    ScheduledTaskJob.load_tasks!
    @ran = []
    ran = @ran
    # Stand-in tasks, so no real work runs. The names are only for this test.
    Rake::Task.define_task("test_sq:first") { ran << "first" }
    Rake::Task.define_task("test_sq:exits") { ran << "exits"; exit 1 }
    Rake::Task.define_task("test_sq:aborts") { ran << "aborts"; abort "boom" }
    Rake::Task.define_task("test_sq:raises") { ran << "raises"; raise "boom" }
    Rake::Task.define_task("test_sq:last") { ran << "last" }
    Rake::Task.define_task("test_sq:with_args", [ :target ]) { |_task, args| ran << "with_args:#{args[:target]}" }
  end

  teardown { Rake::Task.tasks.select { |task| task.name.start_with?("test_sq:") }.each { |task| task.clear } }

  test "runs the tasks in order, with rake-style arguments, and again on the next run" do
    ScheduledTaskJob.perform_now("test_sq:first", "test_sq:with_args[all]", "test_sq:last")
    ScheduledTaskJob.perform_now("test_sq:first")

    assert_equal %w[first with_args:all last first], @ran
  end

  test "a task that exits, aborts or raises never stops the next one or raises out of the job" do
    stderr = $stderr
    $stderr = StringIO.new # abort prints its message
    begin
      assert_nothing_raised { ScheduledTaskJob.perform_now("test_sq:exits", "test_sq:aborts", "test_sq:raises", "test_sq:last") }
    ensure
      $stderr = stderr
    end

    assert_equal %w[exits aborts raises last], @ran
  end

  test "a task name that does not exist is logged and the rest still run" do
    assert_nothing_raised { ScheduledTaskJob.perform_now("test_sq:missing", "test_sq:last") }
    assert_equal %w[last], @ran
  end

  test "uses the Solid Queue adapter on this class only" do
    assert_equal :solid_queue, ScheduledTaskJob.queue_adapter_name.to_sym
    assert_not_equal :solid_queue, ApplicationJob.queue_adapter_name.to_sym
    assert_not_equal :solid_queue, HackatimeSyncJob.queue_adapter_name.to_sym
  end

  test "the concurrency key is the task list, so one list never runs twice at once" do
    assert_equal 1, ScheduledTaskJob.concurrency_limit
    assert_equal :discard, ScheduledTaskJob.concurrency_on_conflict
    assert_equal 1.hour, ScheduledTaskJob.concurrency_duration
    assert_equal "ScheduledTaskJob/a|b", ScheduledTaskJob.new("a", "b").concurrency_key
    assert_not_equal ScheduledTaskJob.new("a").concurrency_key, ScheduledTaskJob.new("b").concurrency_key
  end

  test "every task named in config/recurring.yml is a rake task, and has its own entry in config/job_schedule.yml" do
    names = RECURRING.values.flat_map { |entry| entry.fetch("args") }
    assert_equal 19, names.size
    names.each do |full_name|
      name, = Rake.application.parse_task_string(full_name)
      assert Rake::Task.task_defined?(name), "#{full_name} is in config/recurring.yml but is no rake task"
    end
    scheduled = YAML.load_file(Rails.root.join("config/job_schedule.yml")).fetch("jobs").keys
    names.map { |full_name| Rake.application.parse_task_string(full_name).first }.reject { |name| scheduled.include?(name) }.then do |missing|
      assert_empty missing, "in config/recurring.yml but not in config/job_schedule.yml"
    end
  end

  test "config/recurring.yml has the schedule it replaces: every entry is a ScheduledTaskJob on a known queue with a valid cron line" do
    RECURRING.each do |key, entry|
      assert_equal "ScheduledTaskJob", entry["class"], key
      assert_includes %w[default long], entry["queue"], key
      assert_kind_of Fugit::Cron, Fugit.parse_cron(entry["schedule"]), "#{key}: #{entry['schedule']}"
    end
    schedule = RECURRING.values.to_h { |entry| [ entry["args"], entry["schedule"] ] }
    assert_equal "*/5 * * * *", schedule[[ "notifications:dispatch" ]]
    assert_equal "1-59/5 * * * *", schedule[[ "unified:push" ]]
    assert_equal "2-59/15 * * * *", schedule[[ "dms:decide" ]]
    assert_equal "20 * * * *", schedule[[ "crescent:sync", "terra:sync" ]]
    assert_equal "7 * * * *", schedule[[ "game:settle", "hackatime:sync[all]" ]]
    assert_equal "30 4 * * *", schedule[[ "privacy:purge_tokens", "notifications:prune" ]]
    assert_equal "30 12 * * 0", schedule[[ "r2:sweep" ]]
  end

  test "starts are spread out: every frequency is kept, two tasks at most start on a minute, and no 15-minute task starts in the hours sync's window" do
    minutes = RECURRING.transform_values { |entry| Fugit.parse_cron(entry["schedule"]).minutes || (0..59).to_a }
    frequent = minutes.select { |_, list| list.size > 1 }
    assert_equal({ 12 => 5, 4 => 4 }, frequent.values.map(&:size).tally, "five tasks every 5 minutes and four every 15")
    frequent.each { |key, list| assert_equal [ 60 / list.size ], list.each_cons(2).map { |a, b| b - a }.uniq, "#{key} is not evenly spaced" }

    hours = RECURRING.transform_values { |entry| Fugit.parse_cron(entry["schedule"]).hours || (0..23).to_a }
    starts = RECURRING.keys.flat_map { |key| hours[key].product(minutes[key]) }.tally
    assert_empty starts.select { |_, count| count > 2 }.keys, "[hour, minute] with more than two starts"
    frequent.select { |_, list| list.size == 4 }.each { |key, list| assert_empty list & (7..14).to_a, "#{key} starts during the hours sync" }
  end

  test "solid queue accepts config/recurring.yml and runs nothing outside production" do
    assert_equal({ "development" => {}, "test" => {} }, YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).slice("development", "test"))
    configuration = SolidQueue::Configuration.new(recurring_schedule_file: Rails.root.join("config/recurring.yml"))
    assert_equal({}, configuration.send(:recurring_tasks_config)) # this is the test environment: no entries
  end
end
