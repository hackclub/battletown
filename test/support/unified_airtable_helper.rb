require_relative "fake_airtable"

# Everything the Unified YSWS push tests share: a loopback stand-in for the Approved Projects table (never the real Airtable), the flag on, a token
# that is a known string (so a test can look for it in logs), a cache that remembers (the halt state), approved ships to push, and the create-only
# check after every test: anything but a POST or a GET on the Approved Projects records path fails it.
module UnifiedAirtableHelper
  extend ActiveSupport::Concern

  included do
    include ActiveJob::TestHelper # a queued push job is recorded, never run on a thread after the test

    setup do
      @fake = FakeAirtable.new(Airtable::UnifiedConfig.current)
      @config = Airtable::UnifiedConfig.current.with(base_url: @fake.url, min_interval: 0.0, open_timeout: 1, read_timeout: 1, settle_seconds: 120)
      @was_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      @was_env = ENV["AIRTABLE_TOKEN"]
      ENV["AIRTABLE_TOKEN"] = FakeAirtable::TOKEN
      @pacer = Airtable::Pacer.new(0.0)
    end

    teardown do
      violations = @fake.violations
      @fake.stop
      Rails.cache = @was_cache
      ENV["AIRTABLE_TOKEN"] = @was_env
      assert_empty violations.map { |request| "#{request.verb} #{request.path}" }, "the push may only POST or GET the Approved Projects records path"
    end
  end

  NOW = Time.utc(2026, 12, 3, 15, 0, 0)
  APP_URL = "https://battletown.example.org".freeze
  FIELD = ->(name) { Airtable::UnifiedConfig.current.field(name) }

  def unified_player(email: "player#{SecureRandom.hex(3)}@example.com")
    User.create!(hca_uid: "ident!unified#{SecureRandom.hex(4)}", email: email, display_name: "Player Example", slack_id: "U0SECRETSLACK")
  end

  # An approved ship (straight into the table: these tests are about the push, not the approval), and its outbox row unless `queued: false`.
  def approved_ship(user = nil, repo: "https://github.com/octo/space-farm", demo: "https://octo.example.org/space-farm", coded: 5 * 3600,
                    approved: 4.5 * 3600, description: "Built the cow physics.", project: nil, from: Date.new(2026, 11, 20), to: Date.new(2026, 11, 24),
                    hackatime: [ "space-farm" ], reviewed_at: NOW - 1.day, queued: true, attempts: 0, **push)
    user ||= unified_player
    project ||= Project.create!(user: user, name: "Space Farm", kind: "game")
    days = (from..to).to_a
    daily = days.each_with_index.to_h { |day, index| [ day.iso8601, index.zero? ? coded - (coded / days.size) * (days.size - 1) : coded / days.size ] }
    ship = Ship.create!(user: user, project: project, status: "approved", description: description, repo_url: repo, demo_url: demo, coded_seconds: coded,
                        approved_seconds: approved.to_i, window_start_date: from, window_end_date: to, daily_seconds: daily, hackatime_projects: hackatime,
                        submitted_at: reviewed_at - 1.hour, reviewed_at: reviewed_at, reviewer: users(:onboarded), tutorial_based: false)
    UnifiedAirtablePush.create!(ship: ship, next_attempt_at: NOW - 1.minute, attempts: attempts, **push) if queued
    ship
  end

  def unified_run(**options)
    options[:client] ||= Airtable::Client.new(config: @config, pacer: @pacer)
    UnifiedYsws::Push.run(config: @config, now: NOW, app_url: APP_URL, **options)
  end

  def with_unified_flag(&block) = with_feature(:unified_airtable, &block)
end
