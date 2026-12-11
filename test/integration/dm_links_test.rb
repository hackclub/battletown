require "test_helper"
require_relative "../support/notifications_helper"
require_relative "../support/dms_helper"

# /m/:token (click, redirect) of an engine DM. No sign-in: the DmSend's token is the credential.
class DmLinksTest < ActionDispatch::IntegrationTest
  include NotificationsHelper
  include DmsHelper

  setup do
    @user = create_user
    @message = create_dm(variants: [ { label: "plain", body: "Hi {name}", buttons: [ DmsHelper::LINK_BUTTON, { "label" => "Yes", "kind" => "action", "action_id" => "yes" } ] } ])
    @send = offer(@user, buttons_vars: { project_id: "a b/7" })
    @token = @send.token
  end

  test "a click counts, stamps clicked_at once, and redirects to the button's address with the person's values encoded" do
    get "/m/#{@token}?b=0"
    assert_redirected_to "https://battletown.example/projects/a+b%2F7"
    assert_equal 1, @send.reload.clicks
    first = @send.clicked_at
    assert first

    travel_to 1.hour.from_now do
      get "/m/#{@token}?b=0"
    end
    assert_equal [ 2, first ], [ @send.reload.clicks, @send.clicked_at ]
  end

  test "the redirect needs no sign-in and is never cached or leaked in a referrer" do
    get "/m/#{@token}?b=0"
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_match(/noindex/, response.headers["X-Robots-Tag"])
  end

  test "a button number that is missing, out of range or not a link goes to the dashboard, not anywhere else" do
    [ nil, "9", "-1", "x", "1" ].each do |b|
      get "/m/#{@token}", params: { b: b }.compact
      assert_redirected_to Notifications::Links.dashboard, b.inspect
    end
  end

  test "an unknown token is a plain 404 and counts nothing" do
    get "/m/#{'x' * 32}?b=0"
    assert_response :not_found
    assert_equal 0, @send.reload.clicks
  end

  test "Slack's link preview robot is not counted as a person" do
    get "/m/#{@token}?b=0", headers: { "User-Agent" => "Slackbot-LinkExpanding 1.0 (+https://api.slack.com/robots)" }
    assert_response :redirect
    assert_equal 0, @send.reload.clicks
  end

  test "a template that would build a non-web address is never followed" do
    @message.variants.first.update_columns(buttons: [ { "label" => "x", "kind" => "link", "url_template" => "{project_id}" } ])
    @send.update!(vars: @send.vars.merge("project_id" => "javascript:alert(1)"))
    get "/m/#{@token}?b=0"
    assert_redirected_to Notifications::Links.dashboard
  end

  test "?k= is the n-th url button of the variant's pasted Block Kit: counted and redirected; a bad k goes to the dashboard" do
    button = ->(url) { { "type" => "button", "text" => { "type" => "plain_text", "text" => "Go" }, "url" => url } }
    @message.variants.first.update_columns(blocks: [ { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "Hi" }, "accessory" => button.call("https://a.example/{name}") },
                                                     { "type" => "actions", "elements" => [ button.call("https://b.example/x?p={project_id}"), button.call("javascript:alert(1)") ] } ])
    get "/m/#{@token}?k=0"
    assert_redirected_to "https://a.example/Sam"
    get "/m/#{@token}?k=1"
    assert_redirected_to "https://b.example/x?p=a+b%2F7"
    assert_equal 2, @send.reload.clicks
    assert @send.clicked_at
    [ "2", "3", "-1", "x" ].each do |k|
      get "/m/#{@token}", params: { k: k }
      assert_redirected_to Notifications::Links.dashboard, k
    end
    get "/m/#{@token}?k=0&b=0"
    assert_redirected_to "https://a.example/Sam", "k wins over b"
  end

  test "there is no stop page any more: /m/:token/stop is not a route" do
    get "/m/#{@token}/stop"
    assert_response :not_found
    assert_nil @user.reload.dm_muted_at
  end
end
