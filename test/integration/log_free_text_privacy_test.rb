require "test_helper"
require_relative "../support/profiles_helper"

# Text a teen types or picks must never reach the request log. Rails writes a "Parameters: {...}" line at INFO (the production level), so
# every key that carries free text has to be in config.filter_parameters. Two keys were missing once and are pinned here with real requests:
#   - user[heard_about_other]: the free-text "Tell us where" answer of the onboarding "How did you find us?" step (up to 500 characters)
#   - hackatime_link[shown][]: the Hackatime project names the picker listed (the same names are filtered under hackatime_projects)
# test/integration/log_parameter_classification_test.rb is the guard that finds the next key like these before it ships.
class LogFreeTextPrivacyTest < ActionDispatch::IntegrationTest
  include ProfilesHelper

  HEARD = "PROBE-HEARD-OTHER-my-friend-Jane".freeze
  SHOWN = "PROBE-SHOWN-HACKATIME-NAME".freeze
  ANSWER = "PROBE-QUIZ-ANSWER".freeze

  teardown { reset_omniauth }

  def capture_at_info
    io = StringIO.new
    loggers = [ Rails.logger, ActionController::Base.logger, ActiveRecord::Base.logger ]
    shared = ActiveSupport::Logger.new(io)
    shared.level = Logger::INFO
    Rails.logger = ActionController::Base.logger = ActiveRecord::Base.logger = shared
    yield
    io.string
  ensure
    Rails.logger, ActionController::Base.logger, ActiveRecord::Base.logger = loggers
  end

  test "the free-text 'how did you find us' answer is filtered from the request log" do
    sign_in_as users(:new_user)
    log = capture_at_info do
      patch onboarding_step_path("found"), params: { user: { heard_about: "Something else", heard_about_other: HEARD } }
    end
    assert_includes log, "Parameters:", "the request line was captured"
    assert_not_includes log, HEARD, "heard_about_other must be [FILTERED] in the log"
    assert_not_includes log, "Something else", "heard_about must be [FILTERED] in the log"
  end

  test "the Hackatime project names the picker showed are filtered from the request log" do
    sign_in_as users(:onboarded)
    log = capture_at_info do
      patch link_projects_path, params: { hackatime_link: { shown: [ SHOWN ], hackatime_projects: [ "probe-ticked" ] } }
    end
    assert_includes log, "Parameters:", "the request line was captured"
    assert_not_includes log, SHOWN, "hackatime_link[shown][] must be [FILTERED] in the log"
    assert_not_includes log, "probe-ticked"
  end

  test "a quiz answer on a generic onboarding step is filtered from the request log" do
    sign_in_as users(:new_user)
    log = capture_at_info do
      patch onboarding_step_path("found"), params: { answer: { value: ANSWER, values: [ ANSWER ] } }
    end
    assert_includes log, "Parameters:", "the request line was captured"
    assert_not_includes log, ANSWER
  end

  test "the parameter filter itself covers the keys" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    filtered = filter.filter("user" => { "heard_about_other" => HEARD }, "hackatime_link" => { "shown" => [ SHOWN ] })
    assert_equal "[FILTERED]", filtered.dig("user", "heard_about_other")
    assert_equal "[FILTERED]", filtered.dig("hackatime_link", "shown")
  end
end
