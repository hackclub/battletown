require "test_helper"
require_relative "../support/admin_sign_in"

class ShortLinksTest < ActionDispatch::IntegrationTest
  include AdminSignIn

  BROWSER = { "User-Agent" => AnalyticsHelper::BROWSER_USER_AGENT }.freeze

  setup do
    @link = ShortLink.create!(slug: "poster", utm_source: "zine", utm_medium: "flyer", utm_campaign: "launch", utm_content: "top")
  end

  test "an active link redirects with 302 to the clean destination, with no query string" do
    get "/poster", headers: BROWSER
    assert_response :found
    assert_equal "/", response.headers["Location"].sub(%r{\Ahttps?://[^/]+}, "")
  end

  test "the destination can be another page on the site, still with no query string" do
    ShortLink.create!(slug: "shop-ad", utm_source: "zine", utm_medium: "flyer", utm_campaign: "launch", destination_path: "/shop")
    get "/shop-ad", headers: BROWSER
    assert_redirected_to "/shop"
    assert_no_match(/\?/, response.headers["Location"])
  end

  test "the short link request itself starts the visit with the link's tags" do
    assert_difference -> { AnalyticsVisit.count }, 1 do
      get "/poster", headers: BROWSER
    end
    visit = AnalyticsVisit.order(:id).last
    assert_equal %w[zine flyer launch], [ visit.utm_source, visit.utm_medium, visit.utm_campaign ]
  end

  test "an already live visit keeps its first-touch attribution" do
    get "/?utm_source=discord&utm_medium=social&utm_campaign=launch", headers: BROWSER
    first = AnalyticsVisit.order(:id).last
    assert_no_difference -> { AnalyticsVisit.count } do
      get "/poster", headers: BROWSER
      follow_redirect!
    end
    assert_equal %w[discord social launch], first.reload.slice(:utm_source, :utm_medium, :utm_campaign).values
  end

  test "a bot starts no visit and counts no click" do
    assert_no_difference -> { AnalyticsVisit.count } do
      get "/poster", headers: { "User-Agent" => "Slackbot-LinkExpanding 1.0" }
    end
    assert_response :found
    assert_equal 0, @link.reload.clicks_count
  end

  test "an unknown slug is the normal 404" do
    get "/nothing-here", headers: BROWSER
    assert_response :not_found
  end

  test "an inactive link is a 404 and counts nothing" do
    @link.update!(active: false)
    get "/poster", headers: BROWSER
    assert_response :not_found
    assert_equal 0, @link.reload.clicks_count
  end

  test "existing routes are not shadowed" do
    get "/up"
    assert_response :success
    get "/dashboard"
    assert_not_equal 404, response.status
    get "/admin"
    assert_response :not_found
    get "/haven"
    assert_redirected_to root_path
  end

  test "a click is counted for a person but not for a bot" do
    get "/poster", headers: BROWSER
    get "/poster", headers: BROWSER
    assert_equal 2, @link.reload.clicks_count
    get "/poster", headers: { "User-Agent" => "Slackbot-LinkExpanding 1.0" }
    assert_response :found
    assert_equal 2, @link.reload.clicks_count
  end

  test "a visit through a short link is attributed exactly like the same address typed by hand" do
    get "/poster", headers: BROWSER
    follow_redirect!
    assert_response :success
    through_link = AnalyticsVisit.order(:id).last
    assert_equal %w[zine flyer launch], [ through_link.utm_source, through_link.utm_medium, through_link.utm_campaign ]

    reset!
    get "/?utm_source=zine&utm_medium=flyer&utm_campaign=launch", headers: BROWSER
    by_hand = AnalyticsVisit.order(:id).last
    assert_not_equal through_link.id, by_hand.id
    columns = %w[utm_source utm_medium utm_campaign referral_slug referrer_kind device_class]
    assert_equal through_link.slice(columns), by_hand.slice(columns)
  end

  test "values on the built-in allowlist still attribute as before" do
    ShortLink.create!(slug: "dc", utm_source: "discord", utm_medium: "social", utm_campaign: "launch")
    get "/dc", headers: BROWSER
    follow_redirect!
    assert_equal "discord", AnalyticsVisit.order(:id).last.utm_source
  end

  test "admin pages need an admin: signed out and ordinary players get a 404" do
    [ "/admin/short_links", "/admin/short_links/new", "/admin/short_links/#{@link.id}/edit" ].each do |path|
      get path
      assert_response :not_found, path
    end
    post "/admin/short_links", params: { short_link: { slug: "sneaky", utm_source: "a", utm_medium: "b", utm_campaign: "c" } }
    assert_response :not_found
    assert_nil ShortLink.find_by(slug: "sneaky")

    sign_in_as users(:new_user)
    get "/admin/short_links"
    assert_response :not_found
    patch "/admin/short_links/#{@link.id}", params: { short_link: { active: "0" } }
    assert_response :not_found
    assert @link.reload.active
  end

  test "an admin lists, adds and edits links, each change audited" do
    as_admin(users(:onboarded))
    get "/admin/short_links"
    assert_response :success
    assert_includes response.body, "/poster"
    assert_includes response.body, "http://www.example.com/poster"
    assert_includes response.body, "zine"

    get "/admin/short_links/new"
    assert_response :success

    assert_difference -> { ShortLink.count }, 1 do
      post "/admin/short_links", params: { short_link: { slug: "Banner", utm_source: "slack", utm_medium: "social", utm_campaign: "launch", destination_path: "/", active: "1" } }
    end
    assert_redirected_to "/admin/short_links"
    created = ShortLink.find_by!(slug: "banner")
    assert_equal 1, AdminAuditEvent.where(action: "short_link_created", subject_id: created.id).count

    get "/admin/short_links/#{created.id}/edit"
    assert_response :success
    patch "/admin/short_links/#{created.id}", params: { short_link: { active: "0" } }
    assert_redirected_to "/admin/short_links"
    assert_not created.reload.active
    assert_equal 1, AdminAuditEvent.where(action: "short_link_updated", subject_id: created.id).count

    get "/banner", headers: BROWSER
    assert_response :not_found
  end

  test "the admin form refuses a reserved slug and an outside destination, saving nothing" do
    as_admin(users(:onboarded))
    assert_no_difference -> { ShortLink.count } do
      post "/admin/short_links", params: { short_link: { slug: "shop", utm_source: "a", utm_medium: "b", utm_campaign: "c" } }
      assert_response :unprocessable_content
      post "/admin/short_links", params: { short_link: { slug: "okay", utm_source: "a", utm_medium: "b", utm_campaign: "c", destination_path: "https://evil.example" } }
      assert_response :unprocessable_content
      post "/admin/short_links", params: { short_link: { slug: "poster", utm_source: "a", utm_medium: "b", utm_campaign: "c" } }
      assert_response :unprocessable_content
    end
    assert_empty AdminAuditEvent.where(action: "short_link_created")
  end
end
