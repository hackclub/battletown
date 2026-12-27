require "test_helper"

# Fraudy tests: a real (memory) cache, because the test environment's is a null store; a token and URL that are put back afterwards; and a fake client
# that records what it was asked and answers from a queue. Nothing reaches the network.
#
#   include FraudyHelper
module FraudyHelper
  TOKEN = "fraudy-token-for-tests-1234".freeze

  def self.included(base)
    base.setup do
      @fraudy_cache_was = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      @fraudy_env_was = ENV.values_at("FRAUDY_TOKEN", "FRAUDY_URL")
      ENV["FRAUDY_TOKEN"] = TOKEN
      ENV.delete("FRAUDY_URL")
    end
    base.teardown do
      Rails.cache = @fraudy_cache_was
      ENV["FRAUDY_TOKEN"], ENV["FRAUDY_URL"] = @fraudy_env_was
      ENV.delete("FRAUDY_TOKEN") if @fraudy_env_was[0].nil?
      ENV.delete("FRAUDY_URL") if @fraudy_env_was[1].nil?
    end
  end

  def scored(prediction: "suspicious", human: 36_000, ai: 10_800, deflation: 5_400, total: 31_200)
    Fraudy::Result.new(state: "scored", prediction: prediction, human_seconds: human, ai_seconds: ai, recommended_deflation_seconds: deflation, recommended_total_seconds: total, code: nil, message: nil)
  end

  # Answers each call with the next of `answers` (a Result, or a callable that gets the call's keywords); the last answer repeats. `calls` records them.
  class FakeClient
    attr_reader :calls

    def initialize(*answers)
      @answers = answers
      @calls = []
    end

    def check_fraud(**args)
      @calls << args
      answer = @answers.size > 1 ? @answers.shift : @answers.first
      answer.respond_to?(:call) ? answer.call(**args) : answer
    end
  end

  def connect_hackatime(user, uid: "4321")
    user.hackatime_connection&.destroy
    HackatimeConnection.create!(user: user, hackatime_uid: uid, access_token: "t" * 20, scopes: "profile read", connected_at: Time.current)
    user.reload
  end
end
