require "test_helper"
require_relative "../support/notifications_helper"
require_relative "../support/dms_helper"

# /m/:token (click, redirect) and /m/:token/stop (confirm, mute, undo) of an engine DM. No sign-in: the DmSend's token is the credential.
class DmLinksTest < ActionDispatch::IntegrationTest
  include NotificationsHelper
  include DmsHelper

  setup do
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @user = create_user
    @message = create_dm(variants: [ { label: "plain", body: "Hi {name}", buttons: [ DmsHelper::LINK_BUTTON, { "label" => "Yes", "kind" => "action", "action_id" => "yes" } ] } ])
    @send = offer(@user, buttons_vars: { project_id: "a b/7" })
    @token = @send.token
  end

  teardown { Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed }

  def with_forgery_protection
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  # --- the click ---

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
      assert_redirected_to "#{Notifications::Links.dashboard}", b.inspect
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

  # --- stop ---

  test "GET of the stop page only asks: nothing changes until the button is pressed" do
    get "/m/#{@token}/stop"
    assert_response :success
    assert_select "h1", "Stop these messages?"
    assert_select "form[action=?][method=post] button, form[action=?][method=post] input[type=submit]", "/m/#{@token}/stop", "/m/#{@token}/stop"
    assert_nil @user.reload.dm_muted_at
    assert_nil @send.reload.opted_out_at
  end

  test "POST stops the person's engine DMs and stamps the send, with no sign-in, using the form token from the confirm page" do
    with_forgery_protection do
      get "/m/#{@token}/stop"
      form_token = css_select("form[action='/m/#{@token}/stop'] input[name=authenticity_token]").first["value"]
      post "/m/#{@token}/stop", params: { authenticity_token: form_token }
    end
    assert_response :success
    assert_select "h1", "Messages stopped"
    assert @user.reload.dm_muted_at
    assert @send.reload.opted_out_at
  end

  test "POST and DELETE without the form token are rejected and change nothing" do
    with_forgery_protection do
      post "/m/#{@token}/stop"
      assert_response :unprocessable_content
      delete "/m/#{@token}/stop"
      assert_response :unprocessable_content
    end
    assert_nil @user.reload.dm_muted_at
  end

  test "stopping twice changes nothing the second time, and the page then offers the undo" do
    post "/m/#{@token}/stop"
    stamp = @user.reload.dm_muted_at
    post "/m/#{@token}/stop"
    assert_equal stamp, @user.reload.dm_muted_at
    get "/m/#{@token}/stop"
    assert_select "h1", "Messages stopped"
  end

  test "a muted person is offered nothing by the engine, in any message" do
    post "/m/#{@token}/stop"
    other = create_dm(key: "streak", variants: [ { label: "plain", body: "Hi {name}" } ])
    assert_nil offer(@user.reload, "streak", subject_key: "z")
    assert_not_nil other
    assert_equal :muted, Dms::Engine.check(user: @user, key: "streak", subject_key: "z").last
  end

  test "DELETE undoes it" do
    post "/m/#{@token}/stop"
    delete "/m/#{@token}/stop"
    assert_response :success
    assert_select "h1", "Messages are back on"
    assert_nil @user.reload.dm_muted_at
    assert_nil @send.reload.opted_out_at
  end

  test "an unknown token on the stop page is a 404 with a generic page, and POST and DELETE change nobody" do
    bad = "y" * 32
    get "/m/#{bad}/stop"
    assert_response :not_found
    assert_select "h1", "This link doesn't work"
    post "/m/#{bad}/stop"
    assert_response :not_found
    delete "/m/#{bad}/stop"
    assert_response :not_found
    assert_nil @user.reload.dm_muted_at
  end

  test "the stop link in the message is the stop page of the same token" do
    with_env("APP_URL" => "https://battletown.example") do
      assert_equal "https://battletown.example/m/#{@token}/stop", Notifications::Links.dm_stop(@token)
    end
  end
end
