require "test_helper"
require "rake"

class R2CheckTaskTest < ActiveSupport::TestCase
  include R2StubHelper

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("r2:check")
    Rake::Task["r2:check"].reenable
    Rake::Task["r2:drain"].reenable
    r2_fast_timeouts
  end

  # Runs a task, returning [stdout, exit status or nil].
  def run_task(name)
    status = nil
    output = capture_io do
      Rake::Task[name].invoke
    rescue SystemExit => exit
      status = exit.status
    end.first
    [ output, status ]
  end

  def assert_clean(output)
    [ R2StubHelper::SECRET, R2StubHelper::KEY_ID, R2StubHelper::BUCKET, "127.0.0.1", @r2.port.to_s ].each { |secret| assert_not_includes output, secret }
  end

  test "r2:check prints OK after a real round trip, and records the run" do
    output, status = run_task("r2:check")

    assert_nil status
    assert_equal "r2:check OK put=ok head=ok get=ok list=ok delete=ok gone=ok region=auto path_style=yes checksums=when_required\n", output
    assert_clean output
    assert_empty @r2.keys
    run = JobRun.where(name: "r2:check").order(:id).last
    assert_equal "ok", run.status
  end

  test "r2:check not configured prints the NAMES of the missing settings and exits 1" do
    ENV.delete("R2_BUCKET")
    ENV.delete("R2_SECRET_ACCESS_KEY")

    output, status = run_task("r2:check")

    assert_equal 1, status
    assert_equal "r2:check FAIL step=config problems=R2_BUCKET,R2_SECRET_ACCESS_KEY\n", output
    assert_equal 0, @r2.request_count
    assert_equal "failed", JobRun.where(name: "r2:check").order(:id).last.status
  end

  { put: [ 500, "server" ], head: [ 403, "forbidden" ], get: [ 503, "server" ], delete: [ 500, "server" ] }.each do |verb, (status_code, code)|
    test "r2:check FAIL names the step and the code when #{verb} fails (#{status_code})" do
      @r2.fail_all(verb, status: status_code)

      output, status = run_task("r2:check")

      assert_equal 1, status
      step = verb == :head ? "head" : verb.to_s
      assert_equal "r2:check FAIL step=#{step} code=#{code}\n", output
      assert_clean output
    end
  end

  test "r2:check reports a wrong bucket as a code, never the bucket" do
    ENV["R2_BUCKET"] = "missing-bucket"
    output, status = run_task("r2:check")

    assert_equal 1, status
    assert_equal "r2:check FAIL step=put code=no_bucket\n", output
    assert_clean output
  end

  test "r2:check never needs the flag" do
    assert_not Features.enabled?(:r2_storage)
    output, = run_task("r2:check")
    assert_includes output, "r2:check OK"
  end

  test "r2:drain deletes pending objects, prunes old rows and prints counts only" do
    stored = r2_put_picture
    ImageStore::Deletions.enqueue([ stored.key ])
    ImageStore::Deletions.enqueue([ ImageStore::Keys.generate(:boss) ])
    R2Deletion.create!(object_key: ImageStore::Keys.generate(:shop), deleted_at: 20.days.ago)

    output, status = run_task("r2:drain")

    assert_nil status
    assert_equal "r2:drain done=2 failed=0 cancelled=0 pruned=1 pending=0 stuck=0\n", output
    assert_empty @r2.keys
    assert_clean output
  end

  test "r2:drain with R2 not configured changes nothing and says how many wait" do
    ImageStore::Deletions.enqueue([ ImageStore::Keys.generate(:ship) ])
    ENV.delete("R2_ACCESS_KEY_ID")

    output, status = run_task("r2:drain")

    assert_nil status
    assert_equal "r2:drain not configured pending=1\n", output
    assert_equal 1, R2Deletion.pending.count
  end

  test "r2:drain keeps what it could not delete and counts it" do
    ImageStore::Deletions.enqueue([ ImageStore::Keys.generate(:ship) ])
    @r2.fail_all(:delete, status: 500)

    output, = run_task("r2:drain")

    assert_equal "r2:drain done=0 failed=1 cancelled=0 pruned=0 pending=1 stuck=0\n", output
  end
end
