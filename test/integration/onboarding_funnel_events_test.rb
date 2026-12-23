require "test_helper"

# The anonymous pre-sign-up events the onboarding funnel counts (landing_viewed, onboarding_step_viewed): one per visitor per step, however often
# the page is reloaded, and nothing about the person in any of them. The "visitor" is the visit's random token in the session cookie.
class OnboardingFunnelEventsTest < ActionDispatch::IntegrationTest
  def views(name = :onboarding_step_viewed) = AnalyticsEvent.where(name: name.to_s)

  test "a reload of the landing page or of a step records one event for the visit" do
    3.times { get "/", headers: browser_headers }
    3.times { get onboarding_step_path("age"), headers: browser_headers }

    assert_equal 1, views(:landing_viewed).count
    assert_equal 1, views.where("props->>'step' = 'age'").count
    assert_equal 1, AnalyticsVisit.count
  end

  test "each step is its own event, once, in the same visit" do
    get onboarding_step_path("age"), headers: browser_headers
    patch onboarding_step_path("age"), params: { user: { age_group: "teen" } }, headers: browser_headers
    get onboarding_step_path("prize"), headers: browser_headers
    get onboarding_step_path("prize"), headers: browser_headers

    assert_equal %w[age prize], views.order(:id).map { |event| event.props["step"] }
  end

  test "two visitors each record their own event" do
    get "/", headers: browser_headers
    reset!
    get "/", headers: browser_headers

    assert_equal 2, views(:landing_viewed).count
    assert_equal 2, views(:landing_viewed).distinct.count(:visit_id)
  end

  test "an anonymous event holds no person: no user, no address, no browser, only the step" do
    get "/", headers: browser_headers("Referer" => "https://www.google.com/search?q=secret", "X-Forwarded-For" => "203.0.113.9")
    get onboarding_step_path("age"), headers: browser_headers

    events = AnalyticsEvent.all.to_a
    assert_equal 2, events.size
    assert events.all? { |event| event.user_id.nil? }
    assert_equal [ {}, { "step" => "age" } ], events.map(&:props).sort_by(&:size)
    assert_empty((AnalyticsEvent.column_names + AnalyticsVisit.column_names).grep(/\bip\b|ip_|agent|email|uid|address/i), "no column that could hold a person's details")
    stored = (AnalyticsEvent.all.map(&:attributes) + AnalyticsVisit.all.map(&:attributes)).to_json
    assert_no_match(/203\.0\.113\.9|secret|Mozilla/, stored)
  end

  test "a visitor who sends Do Not Track records nothing, and no visit is started to look in" do
    get "/", headers: browser_headers("DNT" => "1")
    get onboarding_step_path("age"), headers: browser_headers("DNT" => "1")

    assert_equal 0, AnalyticsEvent.count
    assert_equal 0, AnalyticsVisit.count
  end
end
