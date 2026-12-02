require_relative "fake_airtable"

# Everything the Airtable push tests share: a loopback stand-in for Airtable (never the real one), the flags on, a token that is a known
# string (so a test can look for it in logs), a cache that remembers (the halt state), and the create-only check after every test.
module AirtableStubHelper
  extend ActiveSupport::Concern

  included do
    include ActiveJob::TestHelper # a queued push job is recorded, never run on a thread after the test

    setup do
      @fake = FakeAirtable.new(Airtable::Config.current)
      @config = Airtable::Config.current.with(base_url: @fake.url, min_interval: 0.0, open_timeout: 1, read_timeout: 1, settle_seconds: 120)
      @was_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      @was_env = ENV.values_at("AIRTABLE_NPS_TOKEN", "AIRTABLE_API_KEY")
      ENV["AIRTABLE_NPS_TOKEN"] = FakeAirtable::TOKEN
      ENV.delete("AIRTABLE_API_KEY")
      @pacer = Airtable::Pacer.new(0.0)
    end

    teardown do
      violations = @fake.violations
      @fake.stop
      Rails.cache = @was_cache
      ENV["AIRTABLE_NPS_TOKEN"], ENV["AIRTABLE_API_KEY"] = @was_env
      assert_empty violations.map { |request| "#{request.verb} #{request.path}" }, "the push may only POST or GET the NPS records path"
    end
  end

  NOW = Time.utc(2026, 12, 2, 15, 0, 0)

  # A player who answered the survey, with an outbox row waiting.
  def queued_answer(user = nil, score: 9, doing_well: "The boss fights are fun.", improve: "More shop items.", window: nil, attempts: 0, **push)
    @window_offset = (@window_offset || 0) + 1
    user ||= User.create!(hca_uid: "ident!airtable#{SecureRandom.hex(4)}", email: "player#{SecureRandom.hex(3)}@example.com", display_name: "Player Example")
    response = without_feature(:nps_airtable) do
      NpsResponse.create!(user: user, score: score, doing_well: doing_well, improve: improve, source: "orpheus", answered_at: NOW - 1.hour,
                          prompt_window_date: window || Date.new(2026, 12, 1) - @window_offset)
    end
    NpsAirtablePush.create!(nps_response: response, next_attempt_at: NOW - 1.minute, attempts: attempts, **push)
  end

  def push_run(**options)
    options[:client] ||= Airtable::Client.new(config: @config, pacer: @pacer)
    Nps::AirtablePush.run(config: @config, now: NOW, **options)
  end

  # Runs the block with both flags on.
  def with_push_flags(&block) = with_feature(:nps) { with_feature(:nps_airtable, &block) }
end
