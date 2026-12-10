require "test_helper"

# The landing page's two visitor events, sent by its JavaScript: which call-to-action was pressed and which section came into view.
class LandingEventsTest < ActionDispatch::IntegrationTest
  def post_event(params, headers: browser_headers)
    post landing_events_path, params: params.to_json, headers: headers.merge("Content-Type" => "application/json")
  end

  test "an event posted with no CSRF token (a stale cached page on iPhone Safari) is still recorded" do
    was = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    get "/", headers: browser_headers
    post_event({ event: "landing_cta_clicked", cta: "hero" }, headers: browser_headers.merge("X-CSRF-Token" => "stale"))

    assert_response :no_content
    assert_equal 1, AnalyticsEvent.where(name: "landing_cta_clicked").count
  ensure
    ActionController::Base.allow_forgery_protection = was
  end

  test "a press on the hero or final button is recorded with which one it was" do
    get "/", headers: browser_headers
    post_event({ event: "landing_cta_clicked", cta: "hero" })
    post_event({ event: "landing_cta_clicked", cta: "final" })

    assert_response :no_content
    assert_equal [ { "cta" => "final" }, { "cta" => "hero" } ], AnalyticsEvent.where(name: "landing_cta_clicked").map(&:props).sort_by(&:to_s)
    assert_equal AnalyticsVisit.sole.id, AnalyticsEvent.where(name: "landing_cta_clicked").first.visit_id
  end

  test "a section scrolled into view is recorded with its name" do
    get "/", headers: browser_headers
    post_event({ event: "landing_scrolled_to", section: "prizes" })

    assert_response :no_content
    assert_equal [ { "section" => "prizes" } ], AnalyticsEvent.where(name: "landing_scrolled_to").map(&:props)
  end

  test "other events, unknown values and extra properties are refused and stored nothing" do
    get "/", headers: browser_headers
    [ { event: "landing_viewed" }, { event: "signed_up", section: "faq" }, { event: "landing_scrolled_to", section: "https://evil.example/?q=1" },
      { event: "landing_cta_clicked", cta: "nope" }, { event: "landing_cta_clicked" } ].each do |params|
      post_event(params)
      assert_response :unprocessable_entity, params.inspect
    end

    assert_equal 1, AnalyticsEvent.count # only the landing_viewed from the page itself
  end

  test "nothing is recorded without a visit, for a bot, or with Do Not Track" do
    post_event({ event: "landing_scrolled_to", section: "faq" })
    get "/", headers: browser_headers("DNT" => "1")
    post_event({ event: "landing_scrolled_to", section: "faq" }, headers: browser_headers("DNT" => "1"))
    post_event({ event: "landing_scrolled_to", section: "faq" }, headers: { "User-Agent" => "Googlebot/2.1" })

    assert_equal 0, AnalyticsEvent.where(name: "landing_scrolled_to").count
  end

  test "the landing page marks its buttons and sections" do
    get "/", headers: browser_headers

    assert_select "[data-landing-cta=hero]", 1
    assert_select "[data-landing-cta=final]", 1
    assert_select "[data-landing-section]", %w[hero how faq final].size # the "prizes" section (more loot) shows only when the catalogue has those prizes
  end
end
