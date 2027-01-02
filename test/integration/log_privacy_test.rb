require "test_helper"

class LogPrivacyTest < ActionDispatch::IntegrationTest
  test "free-text and profile params are filtered from request logs" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    params = { "user" => { "project_idea" => "my secret idea", "display_name" => "Kid", "time_zone" => "UTC",
                           "email" => "kid@example.com", "prize_key" => "tshirt", "coding_day_names" => [ "monday" ] },
               "code" => "abc", "state" => "xyz" }
    filtered = filter.filter(params)
    assert_equal ActiveSupport::ParameterFilter::FILTERED, filtered.dig("user", "project_idea")
    %w[display_name time_zone email prize_key coding_day_names].each do |key|
      assert_equal ActiveSupport::ParameterFilter::FILTERED, filtered.dig("user", key), key
    end
    assert_equal ActiveSupport::ParameterFilter::FILTERED, filtered["code"]
    assert_equal ActiveSupport::ParameterFilter::FILTERED, filtered["state"]
  end

  # The token in these paths is the whole credential (an invite to a team, an unsubscribe), and Rails filters only the query string: the
  # request line in the log must not carry it (config/initializers/filter_path_tokens.rb). /feedback/<token> is not here: that route was removed,
  # and a path with no route is logged in full by the RoutingError message, which this filter cannot reach.
  test "bearer tokens in the URL path never reach the request log" do
    secret = "TOKENSECRET#{SecureRandom.hex(8)}"
    %w[team email].each { |name| Flipper.enable(name) }
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    begin
      [ "/team/join/#{secret}", "/email/unsubscribe/#{secret}" ].each { |path| get path }
    ensure
      Rails.logger = original
    end
    log = io.string
    assert_includes log, 'Started GET "/team/join/[FILTERED]"'
    assert_includes log, 'Started GET "/email/unsubscribe/[FILTERED]"'
    assert_not_includes log, secret

    get "/onboarding/age?x=1"
    assert_equal "/onboarding/age?x=1", request.filtered_path, "other paths are untouched"
  end
end
