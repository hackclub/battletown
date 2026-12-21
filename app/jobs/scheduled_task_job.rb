# Runs scheduled rake tasks inside the Solid Queue worker, in order, in this process (config/recurring.yml lists each schedule). This replaces the
# Orchard cron jobs, which stay on the build that was live when each was last saved. The supervisor runs inside Puma (SOLID_QUEUE_IN_PUMA=1,
# config/puma.rb), so the tasks always run the code of the deployment that is serving the site.
#
# Only this class uses Solid Queue: every other job keeps the app's :async adapter (config/environments/production.rb).
#
# A task name may carry arguments in rake's own form, "hackatime:sync[all]". A task that fails, aborts or calls `exit` (several do, to show a failed
# scheduled run) never stops the worker or the tasks after it: SystemExit is rescued here and logged by class only. Each task records its own runs
# with JobRun.record inside its rake file, which is what the ops watchdog and /admin read. No retries: the next schedule is the retry.
# Rake is not loaded in a web process (only `rails` commands load it), so the job requires it itself.
require "rake"

class ScheduledTaskJob < ApplicationJob
  self.queue_adapter = :solid_queue

  # The same list never runs twice at once (two Puma pods overlap during a rolling deploy): the later one is dropped, not queued behind. The hour
  # outlasts the longest task (the Hackatime sync); a job that dies without releasing it frees it after that.
  limits_concurrency to: 1, key: ->(*task_names) { task_names.join("|") }, duration: 1.hour, on_conflict: :discard

  LOAD_LOCK = Mutex.new

  # Loads the rake tasks once per process. `environment` is invoked up front so two threads starting different tasks never meet inside it.
  def self.load_tasks!
    LOAD_LOCK.synchronize do
      Rails.application.load_tasks unless Rake::Task.task_defined?("environment")
      Rake::Task["environment"].invoke
    end
  end

  def perform(*task_names)
    self.class.load_tasks!
    task_names.each { |task_name| run_task(task_name) }
  end

  private

  def run_task(task_name)
    name, args = Rake.application.parse_task_string(task_name)
    task = Rake::Task[name]
    task.reenable
    task.invoke(*args)
    Rails.logger.info("ScheduledTaskJob #{name} finished")
  rescue SystemExit => error
    Rails.logger.warn("ScheduledTaskJob #{name} exited (status #{error.status})")
  rescue StandardError => error
    Rails.logger.error("ScheduledTaskJob #{name} failed (#{error.class.name})")
  end
end
