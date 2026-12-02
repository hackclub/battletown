ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"
require_relative "support/features_helper"
require_relative "support/analytics_helper"
require_relative "support/stub_method"
require_relative "support/onboarding_quiz"

Analytics::Views.ensure_current!

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)
    # The insights views are SQL, outside db/schema.rb: a schema load builds them, and this rebuilds them when the SQL file changed since (cheap otherwise).
    parallelize_setup { |_worker| Analytics::Views.ensure_current! }

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    include FeaturesHelper
    include AnalyticsHelper
    include StubMethod

    # A ship submitted on an empty chain starts it (Bosses::Assign), and a test that cannot run inside a rolled-back transaction commits that
    # first boss, its settings row and the week figure. Left behind they would be the live boss of every test after it on this worker, and
    # `bosses_one_live` would refuse the next `make_boss`. The test's own teardown has already removed its users (and so its ships).
    teardown do
      unless use_transactional_tests
        Ship.where.not(boss_id: nil).update_all(boss_id: nil)
        [ Boss, BossSetting, BossName, WeekActivity ].each(&:delete_all)
      end
    end

    # Add more helper methods to be used by all tests here...
  end
end

# Throttle counters would leak across tests; the throttling test turns Rack::Attack back on explicitly.
Rack::Attack.enabled = false

ActionDispatch::IntegrationTest.include OnboardingQuiz
