ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

# Load every class now, under the test environment, rather than on first use. A class loads once, and what it reads while loading is fixed from then on:
# SessionsController skips the CSRF check `if Rails.env.development?`, so when the first test of a process to reach it was one that swaps
# Rails.env to "development" (sessions_test), the controller kept the skip for the rest of that process and route_security_test then got a 404 where it
# expected a 422. Which test runs first changes with the seed and the worker, so this failed on some CI runs and never on the same test twice.
Rails.application.eager_load!

# ProcessCache picks its store the first time anything asks for it: a null store in test, a real in-memory one otherwise (`Rails.env.test?`). Several tests
# swap Rails.env to "development" around a request (sessions_test, staff_ui_test, basecoat_test, dev_simulator_panel_test), so when one of those was the first
# to reach it in a process, the process kept a real store for good. Then a flag written once per person per day (AnalyticsSiteDay.touch, whose fixtures
# have the same ids in every test), a count kept for a minute (the landing page's onboarded count) or a shop image cached by hash stuck from one test into
# the next, and a test passed or failed by which test had run before it. Choose now, under the test environment.
ProcessCache.store
require_relative "support/features_helper"
require_relative "support/analytics_helper"
require_relative "support/stub_method"
require_relative "support/sale_helper"
require_relative "support/onboarding_quiz"
require_relative "support/orders_list"
require_relative "support/throttle_window"
require_relative "support/no_real_network"
require_relative "support/r2_stub_helper"
require_relative "support/ship_ticks_helper"

# A developer's .env (dotenv-rails loads it in test) may hold real R2 credentials. A test must never be able to reach them: remove every R2_*
# variable now, and ImageStore::Config in the test environment accepts only an explicit loopback R2_ENDPOINT anyway (R2StubHelper sets one).
ImageStore::Config::ENV_NAMES.each { |name| ENV.delete(name) }

Analytics::Views.ensure_current!

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)
    # The insights views are SQL, outside db/schema.rb: a schema load builds them, and this rebuilds them when the SQL file changed since (cheap otherwise).
    parallelize_setup { |_worker| Analytics::Views.ensure_current! }
    # Rails makes one database per worker (battletown_test<suffix>_<n>) and never drops it, so every run leaked them. Drop this worker's own database when it
    # ends, but only one ending in _<n>: the main test database (and a TEST_DB_SUFFIX one) stays.
    parallelize_teardown do |_worker|
      config = ActiveRecord::Base.connection_db_config
      name = config.database
      ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
      if name.match?(/_\d+\z/) && name.start_with?("battletown_test")
        begin
          ActiveRecord::Base.establish_connection(config.configuration_hash.merge(database: "postgres"))
          ActiveRecord::Base.connection.drop_database(name)
        rescue StandardError => e
          warn "Could not drop #{name}: #{e.message}"
        end
      end
    end

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    include FeaturesHelper
    include AnalyticsHelper
    include StubMethod
    include SaleHelper
    include ThrottleWindow

    # Shipping closes for real on a date (Ships::Deadline): off here, so a test that ships does not depend on the day it runs. deadline_test turns it on.
    setup { Ships::Deadline.enforced = false }
    teardown { Ships::Deadline.enforced = true }

    setup { NoRealNetwork.enabled = !is_a?(ActionDispatch::SystemTestCase) }
    teardown { NoRealNetwork.enabled = false }

    # Most of the suite sets an environment variable here and there (ADMIN_HCA_UIDS, APP_URL, feature switches). One that a test forgets to put
    # back changes the test that happens to run next in that process, which is a different test on every run: so every test starts from, and
    # leaves, the environment it was given.
    setup { @environment_before_test = ENV.to_h }
    teardown { ENV.replace(@environment_before_test) if @environment_before_test && ENV.to_h != @environment_before_test }

    # The Unified YSWS DB search for a possible double claim (UnifiedYsws::DoubleClaim) never reaches Airtable from a test: by default it finds nothing, so a
    # test that approves a ship is not stopped by "could not be checked". A test of the check itself sets a `searcher` (or passes a client of a stand-in).
    # A test that swaps Rails.cache and fails in its setup before saving the old one would restore nil in its teardown and break every test after it.
    # Put back the cache the test started with, whatever the test did.
    setup { @cache_before_test = Rails.cache }
    teardown { Rails.cache = @cache_before_test if @cache_before_test && !Rails.cache.equal?(@cache_before_test) }

    setup { UnifiedYsws::DoubleClaim.searcher = ->(_ship, _email) { [] } }
    teardown { UnifiedYsws::DoubleClaim.searcher = nil }

    # A ship submitted on an empty chain starts it (Bosses::Assign), and a test that cannot run inside a rolled-back transaction commits that
    # first boss, its settings row and the week figure. Left behind they would be the live boss of every test after it on this worker, and
    # `bosses_one_live` would refuse the next `make_boss`. The test's own teardown has already removed its users (and so its ships).
    teardown do
      unless use_transactional_tests
        Ship.where.not(boss_id: nil).update_all(boss_id: nil)
        [ Boss, BossSetting, BossName, WeekActivity ].each(&:delete_all)
        # A thread this test started that finished with its connection still leased (a model that runs SQL on `connection` leases it for
        # the thread for good) holds a place in the pool of five until something reaps it, and the pool only does that when it runs out.
        ActiveRecord::Base.connection_pool.reap
      end
    end

    # Add more helper methods to be used by all tests here...
  end
end

# Throttle counters would leak across tests; the throttling test turns Rack::Attack back on explicitly.
Rack::Attack.enabled = false

ActionDispatch::IntegrationTest.include OnboardingQuiz
ActionDispatch::IntegrationTest.include OrdersList
ActionDispatch::IntegrationTest.prepend ShipTicksHelper
