require_relative "fake_airtable"
require_relative "fake_hca"
require_relative "r2_stub_helper"

# Everything the Unified YSWS push tests share. NOTHING here reaches the real Airtable, Hack Club Auth or R2:
#   - @fake    a loopback stand-in for Battletown's submission table (configured with made-up ids: the real config's are blank until the base exists)
#   - @unified a loopback stand-in for the Unified "Approved Projects" table, which the push may only READ
#   - @hca     a loopback Hack Club Auth answering GET /api/v1/me with an example identity (FakeHca)
#   - @r2      a loopback R2 (R2StubHelper), so screenshot links are signed for a stand-in bucket
# The flag on, a known token (so a test can look for it), a cache that remembers (the halt state), and after every test the create-only check:
# anything but a POST or GET on the submission path, or anything but a GET on the Unified path, fails it.
module UnifiedAirtableHelper
  extend ActiveSupport::Concern

  NOW = Time.utc(2026, 12, 3, 15, 0, 0)
  APP_URL = "https://battletown.example.org".freeze
  # Made-up, well-formed ids for the submission table (the real ones are blank in config/airtable.yml until the owner makes the base).
  SUBMISSION_FIELDS = Airtable::SubmissionConfig::LOGICAL_FIELDS.each_with_index.to_h { |name, index| [ name, "fld#{format('%014d', index + 1)}" ] }.freeze
  FIELD = ->(name) { SUBMISSION_FIELDS.fetch(name) }
  LOOKUP = ->(name) { Airtable::UnifiedLookupConfig.current.field(name) }
  # Example details only: nobody real.
  IDENTITY = {
    "id" => "ident!example", "first_name" => "Pat", "last_name" => "Example", "primary_email" => "pat.example@example.com", "birthday" => "2010-05-04",
    "phone_number" => "+15555550199", "slack_id" => "U0EXAMPLE", "verification_status" => "verified",
    "addresses" => [ FakeHca.address("addr_home", primary: true, line_2: "Unit 9", postal_code: "12345") ]
  }.freeze

  included do
    include R2StubHelper # its own setup, teardown and ActiveJob::TestHelper

    setup do
      # Every test sets the submission config it runs with: a configured one here (made-up ids), a blank one where a test asks for it
      # (`blank_submission_config`). None depends on what is committed in config/airtable.yml, so pasting the real ids there changes no test.
      @config_was = Airtable::SubmissionConfig.instance_variable_get(:@current)
      base = Airtable::SubmissionConfig.from_hash(Rails.application.config_for(:airtable).fetch(:unified_submissions))
      @config = base.with(base_id: "appTESTSUBMISSION", table_id: "tblTESTSUBMISSION", fields: SUBMISSION_FIELDS)
      @fake = FakeAirtable.new(@config)
      @config = @config.with(base_url: @fake.url, min_interval: 0.0, open_timeout: 1, read_timeout: 1, settle_seconds: 120)
      Airtable::SubmissionConfig.instance_variable_set(:@current, @config)
      @unified = FakeAirtable.new(Airtable::UnifiedLookupConfig.current)
      @lookup_config = Airtable::UnifiedLookupConfig.current.with(base_url: @unified.url, min_interval: 0.0, open_timeout: 1, read_timeout: 1)
      @hca = FakeHca.new(sub: "ident!example")
      @hca.me = [ 200, { "identity" => IDENTITY.deep_dup, "scopes" => %w[openid profile email name address verification_status slack_id basic_info] } ]
      @hca_issuer_was = Rails.configuration.x.hca.issuer
      Rails.configuration.x.hca.issuer = @hca.url
      @was_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      @was_env = ENV["AIRTABLE_TOKEN"]
      ENV["AIRTABLE_TOKEN"] = FakeAirtable::TOKEN
      @pacer = Airtable::Pacer.new(0.0)
    end

    teardown do
      violations = @fake.violations.map { |request| "submission #{request.verb} #{request.path}" } +
                   @unified.violations.map { |request| "unified #{request.verb} #{request.path}" }
      [ @fake, @unified, @hca ].each(&:stop)
      Airtable::SubmissionConfig.instance_variable_set(:@current, @config_was)
      Rails.configuration.x.hca.issuer = @hca_issuer_was
      Rails.cache = @was_cache
      ENV["AIRTABLE_TOKEN"] = @was_env
      assert_empty violations, "the push may only POST or GET its submission table and only GET the Unified table"
    end
  end

  def unified_player(email: "player#{SecureRandom.hex(3)}@example.com", credential: true)
    user = User.create!(hca_uid: "ident!unified#{SecureRandom.hex(4)}", email: email, display_name: "Player Example", slack_id: "U0SECRETSLACK",
                        verification_status: "verified", ysws_eligible: true)
    give_credential(user) if credential
    user
  end

  # The sign-in token the player left (FakeHca answers /api/v1/me for it).
  def give_credential(user, expires_at: NOW + 1.day)
    HcaCredential.create!(user: user, access_token: FakeHca::ACCESS_TOKEN, scopes: "openid profile email name address verification_status slack_id basic_info",
                          expires_at: expires_at, connected_at: NOW - 1.hour)
  end

  # An approved ship (straight into the table: these tests are about the push, not the approval) with a screenshot in R2 unless `screenshot` says
  # otherwise (:none, or :postgres for one still in the database), and its outbox row unless `queued: false`.
  def approved_ship(user = nil, repo: "https://github.com/octo/space-farm", demo: "https://octo.example.org/space-farm", coded: 5 * 3600,
                    approved: 4.5 * 3600, description: "Built the cow physics.", project: nil, from: Date.new(2026, 11, 20), to: Date.new(2026, 11, 24),
                    hackatime: [ "space-farm" ], reviewed_at: NOW - 1.day, queued: true, attempts: 0, screenshot: :r2, **push)
    user ||= unified_player
    project ||= Project.create!(user: user, name: "Space Farm", kind: "game")
    days = (from..to).to_a
    daily = days.each_with_index.to_h { |day, index| [ day.iso8601, index.zero? ? coded - (coded / days.size) * (days.size - 1) : coded / days.size ] }
    ship = Ship.create!(user: user, project: project, status: "approved", description: description, repo_url: repo, demo_url: demo, coded_seconds: coded,
                        approved_seconds: approved.to_i, window_start_date: from, window_end_date: to, daily_seconds: daily, hackatime_projects: hackatime,
                        submitted_at: reviewed_at - 1.hour, reviewed_at: reviewed_at, reviewer: users(:onboarded), tutorial_based: false)
    add_screenshot(ship, screenshot)
    UnifiedAirtablePush.create!(ship: ship, next_attempt_at: NOW - 1.minute, attempts: attempts, **push) if queued
    ship
  end

  # :r2 (in R2, uploaded under the "goes to Hack Club" copy), :old_consent (in R2, uploaded before that copy: never sent), :postgres (consented,
  # but still in the database), :none.
  def add_screenshot(ship, where, position: 1)
    case where
    when :r2, :old_consent
      ShipImage.create!(ship: ship, user_id: ship.user_id, position: position, content: nil, storage_key: ImageStore::Keys.generate(:ship),
                        storage_content_type: "image/webp", byte_size: 12, width: 1, height: 1, sha256: SecureRandom.hex(32),
                        hack_club_consent_at: (NOW - 2.days if where == :r2))
    when :postgres
      ShipImage.create!(ship: ship, user_id: ship.user_id, position: position, content: "RIFFguard", byte_size: 9, width: 1, height: 1, sha256: SecureRandom.hex(32),
                        hack_club_consent_at: NOW - 2.days)
    end
  end

  def unified_run(**options)
    options[:client] ||= Airtable::Client.new(config: @config, pacer: @pacer)
    options[:lookup_client] ||= Airtable::Client.new(config: @lookup_config, pacer: @pacer)
    UnifiedYsws::Push.run(config: @config, lookup_config: @lookup_config, now: NOW, app_url: APP_URL, **options)
  end

  def identity(**changes) = Hca::Me::Identity.new(**{ first_name: "Pat", last_name: "Example", email: "pat.example@example.com", birthday: Date.new(2010, 5, 4),
                                                       address: Hca::Address.from_hca(IDENTITY["addresses"].first) }.merge(changes))

  def with_unified_flag(&block) = with_feature(:unified_airtable, &block)

  def health = UnifiedYsws::Push.health

  # The submission config with no base, table or field ids: what the owner has before making the base.
  def blank_submission_config = @config.with(base_id: "", table_id: "", fields: {})

  # Runs the block with `config` as Airtable::SubmissionConfig.current (the test's configured one is put back after).
  def with_submission_config(config)
    Airtable::SubmissionConfig.instance_variable_set(:@current, config)
    yield
  ensure
    Airtable::SubmissionConfig.instance_variable_set(:@current, @config)
  end
end
