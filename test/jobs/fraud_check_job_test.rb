require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/fraudy_helper"

class FraudCheckJobTest < ActiveJob::TestCase
  include ShipsTestSupport
  include FraudyHelper

  setup do
    @user = connect_hackatime(users(:onboarded))
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    @ship = submit_ship(make_project(@user))
    clear_enqueued_jobs
  end

  test "runs the check for the ship" do
    with_feature(:fraud_check) do
      Ships::FraudCheck.request(@ship)
      client = FakeClient.new(scored)
      stub_method(Github::Repos, :canonical_name, ->(*) { nil }) { stub_method(Fraudy::Client, :check_fraud, ->(**args) { client.check_fraud(**args) }) { FraudCheckJob.perform_now(@ship.id) } }
      assert_equal %w[scored], Ships::FraudCheck.status(@ship).map { |row| row[:state] }
    end
  end

  test "a missing ship is ignored and a failure never raises or logs the token" do
    assert_nothing_raised { FraudCheckJob.perform_now(0) }
    logged = StringIO.new
    logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(logged)
    begin
      stub_method(Ships::FraudCheck, :run, ->(*, **) { raise "boom #{FraudyHelper::TOKEN}" }) { assert_nothing_raised { FraudCheckJob.perform_now(@ship.id) } }
    ensure
      Rails.logger = logger
    end
    assert_match(/FraudCheckJob failed for ship #{@ship.id} \(RuntimeError\)/, logged.string)
    assert_not_includes logged.string, FraudyHelper::TOKEN
  end

  test "it does nothing with the flag off" do
    without_feature(:fraud_check) do
      client = FakeClient.new(scored)
      stub_method(Github::Repos, :canonical_name, ->(*) { nil }) { stub_method(Fraudy::Client, :check_fraud, ->(**args) { client.check_fraud(**args) }) { FraudCheckJob.perform_now(@ship.id) } }
      assert_empty client.calls
    end
  end

  test "it has its own one-thread adapter in production only, and leaves every other job alone" do
    assert_not_equal ActiveJob::Base.queue_adapter, FraudCheckJob.queue_adapter if Rails.env.production?
    source = File.read(Rails.root.join("app/jobs/fraud_check_job.rb"))
    assert_match(/max_threads: 1\) if Rails\.env\.production\?/, source)
    # The same assignment on a throwaway subclass: it changes that class and nothing else.
    adapter = ActiveJob::QueueAdapters::AsyncAdapter.new(min_threads: 0, max_threads: 1)
    probe = Class.new(ApplicationJob) { self.queue_adapter = adapter }
    assert_same adapter, probe.queue_adapter
    assert_not_same adapter, ApplicationJob.queue_adapter
    assert_not_same adapter, YswsSyncJob.queue_adapter
  ensure
    adapter&.shutdown
  end
end
