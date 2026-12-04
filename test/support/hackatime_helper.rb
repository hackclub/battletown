require_relative "fake_hackatime"

module HackatimeHelper
  SECRET_TOKEN = "tok-secret-access-0123456789".freeze
  SECRET_REFRESH = "tok-secret-refresh-0123456789".freeze

  # Points the app's Hackatime client at a local fake for this test. Every test that starts one must stop it (stop_fake_hackatime, usually in
  # teardown): the base URL is process-wide, so a fake left running would answer for every later test in the worker. after_teardown below
  # fails the test that forgot, and puts the real URL back so nothing later is affected. Starting a second fake in one test keeps the real URL.
  def start_fake_hackatime
    @fake_hackatime&.stop if @fake_hackatime_running
    @original_hackatime_url = Rails.configuration.x.hackatime.base_url unless @fake_hackatime_running
    @fake_hackatime = FakeHackatime.new
    @fake_hackatime_running = true
    Rails.configuration.x.hackatime.base_url = @fake_hackatime.url
    @fake_hackatime
  end

  def stop_fake_hackatime
    Rails.configuration.x.hackatime.base_url = @original_hackatime_url if @original_hackatime_url
    @fake_hackatime&.stop
    @fake_hackatime_running = false
  end

  # The guard: runs after the test's own teardown (ActiveSupport runs teardown callbacks inside after_teardown, so `super` first).
  def after_teardown
    super
  ensure
    if @fake_hackatime_running
      stop_fake_hackatime
      flunk "#{self.class.name}##{name} started a fake Hackatime and never stopped it: call stop_fake_hackatime in its teardown"
    end
  end

  def connect_hackatime(user, uid: "4242", access_token: SECRET_TOKEN, refresh_token: nil, expires_at: nil, **attributes)
    HackatimeConnection.create!({ user: user, hackatime_uid: uid, access_token: access_token, refresh_token: refresh_token,
                                  expires_at: expires_at, scopes: "profile read", connected_at: Time.current }.merge(attributes))
  end

  # Makes Rails.env.production? true for the block (Minitest 6 no longer ships stub).
  def as_production
    original = Rails.method(:env)
    Rails.define_singleton_method(:env) { ActiveSupport::EnvironmentInquirer.new("production") }
    yield
  ensure
    Rails.define_singleton_method(:env, original)
  end

  # Runs the block with Rails.logger writing to a string, and returns everything it logged.
  def capture_logs
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = original
  end
end
