require "test_helper"

class ServerWarmupTest < ActiveSupport::TestCase
  setup do
    @io = StringIO.new
    @logger = ActiveSupport::Logger.new(@io)
  end

  test "reads every model's columns and renders the signed-out pages, leaving no analytics behind" do
    Rails.application.eager_load! # production eager loads, so every model is known by the time config.ru runs
    result = nil
    assert_no_difference -> { AnalyticsVisit.count + AnalyticsEvent.count } do
      result = ServerWarmup.call(logger: @logger)
    end
    assert_operator result[:schema], :>=, 40
    assert_equal({ "/" => 200, "/manifest.json" => 200 }, result[:pages])
    assert_match(/Server warm-up: \d+ tables/, @io.string)
  end

  test "a page that fails is skipped and logged by class only; the server still starts" do
    broken = Class.new do
      def config = Rails.application.config
      def call(_env) = raise(ActiveRecord::ConnectionNotEstablished, "could not connect to db.example as secret-user")
    end.new
    result = ServerWarmup.call(app: broken, logger: @logger)
    assert_equal({ "/" => nil, "/manifest.json" => nil }, result[:pages])
    assert_match(/skipped \(ActiveRecord::ConnectionNotEstablished\)/, @io.string)
    assert_no_match(/secret-user|db\.example/, @io.string)
  end
end
