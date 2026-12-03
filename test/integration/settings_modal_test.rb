require "test_helper"
require_relative "../support/profiles_helper"
require_relative "../support/hackatime_helper"

# Settings as a pop-up over the dashboard and the Armoury: the gear menu's link and the empty <dialog>, GET /settings answered with the frame's content
# only for a Turbo Frame request (and as the full page for everyone else), and saving from inside the pop-up (the section is drawn again with "Saved",
# nothing redirects). The page's own behaviour is pinned in settings_page_test.rb.
class SettingsModalTest < ActionDispatch::IntegrationTest
  include ProfilesHelper
  include HackatimeHelper

  FRAME = { "Turbo-Frame" => "settings" }.freeze

  setup { @user = users(:onboarded) }
  teardown { reset_omniauth }

  test "the gear menu's Settings item opens the pop-up (data-turbo-frame) and still links to the real page, on the dashboard and the Armoury" do
    sign_in_as @user
    [ dashboard_path, shop_path ].each do |path|
      get path
      assert_response :success
      assert_select ".account-menu a.account-menu__item[href='#{settings_path}'][data-turbo-frame=settings][role=menuitem]", text: "Settings", count: 1, message: path
      assert_select ".account-menu a.account-menu__item[href='#{admin_root_path}'][data-turbo-frame]", 0, "only Settings opens a pop-up"
    end
  end

  test "the pop-up is a dialog labelled by its title, with a named close button and one empty frame that is only filled when it is opened" do
    sign_in_as @user
    [ dashboard_path, shop_path ].each do |path|
      get path
      assert_select "dialog.modal--settings[aria-labelledby=settings-title][data-controller=modal][data-modal-frame-value=settings]", 1, path
      assert_select "dialog.modal--settings h2#settings-title", text: "Settings"
      assert_select "dialog.modal--settings button[type=button][aria-label='Close settings'][data-action='modal#close']", 1
      assert_select "dialog.modal--settings turbo-frame#settings", 1
      assert_select "dialog.modal--settings turbo-frame#settings[src]", 0, "nothing is fetched until the gear's Settings item is used"
      assert_select "dialog.modal--settings turbo-frame#settings form", 0
      assert_select "dialog.modal--settings turbo-frame#settings[loading]", 0
    end
  end

  test "the close button sits inside the header's padding: in the flow, never absolutely placed at the sheet's corner, with the same room above it as to its right" do
    css = Rails.root.join("app/assets/stylesheets/settings.css").read
    close_rule = css[/^\.settings-sheet__head \.settings-sheet__close \{[^}]*\}/]
    assert close_rule, "the close button's rule must out-rank the Armoury's .shop-sheet__close (position: absolute, loaded after settings.css)"
    assert_match(/position: static/, close_rule)
    assert_no_match(/(?:^|[\s;{])(?:top|right|bottom|left|margin[a-z-]*|translate|transform): *-/, close_rule, "no negative offsets on the close button")
    head_rule = css[/^\.settings-sheet__head \{[^}]*\}/m]
    assert_match(/padding: var\(--head-pad\) var\(--head-pad\) var\(--head-pad\) /, head_rule, "top, right and bottom room around the button are the same value")
    assert_match(/align-items: flex-start/, head_rule, "a title that wraps must not move the button off the top-right padding")
  end

  test "the pop-up and the frame carry no inline style, script or handler" do
    sign_in_as @user
    get dashboard_path
    assert_select "dialog.modal--settings [style], dialog.modal--settings script, dialog.modal--settings [onclick], dialog.modal--settings [onsubmit]", 0
    get settings_path, headers: FRAME
    assert_select "[style], script, [onclick], [onsubmit], [onchange]", 0
  end

  test "other pages keep Settings as a plain page link, and pages without the gear have no pop-up" do
    sign_in_as @user
    get orders_path
    assert_select "footer a[href='#{settings_path}']:not([data-turbo-frame])", text: "Settings", count: 1
    assert_select "dialog.modal--settings", 0
  end

  test "someone who has not finished onboarding gets no pop-up" do
    sign_in_as users(:new_user)
    get dashboard_path
    assert_select "dialog.modal--settings", 0
  end

  test "GET /settings is still the full page for a normal request" do
    sign_in_as @user
    get settings_path
    assert_response :success
    assert_select "title", "Settings - Battletown"
    assert_select "h1", text: "Settings", count: 1
    assert_select "a.skip-link", 1
    assert_select "footer", 1
    assert_select "turbo-frame", 0, "the page's forms are plain forms"
    assert_select "form[action='#{settings_notifications_path}'][data-turbo=false]", 1
    assert_select "form[action='#{settings_profile_path}'][data-turbo=false]", 1
    %w[notifications hackatime profile].each { |id| assert_select "section##{id}[aria-labelledby='#{id}-heading']", 1 }
    assert_select "#profile-heading", text: "Name and picture"
    assert_select ".settings-saved", 0
  end

  test "a Turbo Frame request for the pop-up's frame gets the frame's content and no layout" do
    sign_in_as @user
    get settings_path, headers: FRAME
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "turbo-frame#settings", 1
    assert_select "a.skip-link", 0
    assert_select "footer", 0
    assert_select "nav", 0
    assert_select "h1", 0
    assert_select "main", 0
    %w[notifications hackatime profile].each do |id|
      assert_select "turbo-frame#settings > turbo-frame#settings_#{id} > section##{id}[aria-labelledby='#{id}-heading']", 1
    end
    assert_select "#notifications-heading", text: "Notifications"
    assert_select "#hackatime-heading", text: "Hackatime"
    assert_select "#profile-heading", text: "Profile"
    assert_select "form[action='#{settings_notifications_path}'][method=post]:not([data-turbo])", 1, "saved from inside the frame by Turbo"
    assert_select "form[action='#{settings_profile_path}']:not([data-turbo])", 1
    assert_select "#notifications input[type=checkbox][role=switch]", minimum: 1
    assert_select ".settings-saved", 0
  end

  test "a frame request from anywhere else is still the page" do
    sign_in_as @user
    get settings_path, headers: { "Turbo-Frame" => "new_project" }
    assert_select "h1", text: "Settings"
  end

  test "the frame needs sign-in and onboarding exactly like the page" do
    get settings_path, headers: FRAME
    assert_redirected_to root_path
    patch settings_notifications_path, headers: { "Turbo-Frame" => "settings_notifications" }
    assert_redirected_to root_path
    sign_in_as users(:new_user)
    get settings_path, headers: FRAME
    assert_redirected_to onboarding_path
    patch settings_profile_path, headers: { "Turbo-Frame" => "settings_profile" }
    assert_redirected_to onboarding_path
    delete hackatime_path, headers: { "Turbo-Frame" => "settings_hackatime" }
    assert_redirected_to onboarding_path
  end

  test "saving the notification switches from inside the pop-up draws the section again with Saved, and keeps its flash for later" do
    sign_in_as @user
    patch settings_notifications_path, params: { preferences: { ship_approved: "0" } }, headers: { "Turbo-Frame" => "settings_notifications" }
    assert_response :success
    assert_select "turbo-frame#settings_notifications section#notifications", 1
    assert_select "#notifications .settings-saved[role=status][tabindex='-1'][data-controller=settings-saved]", text: /Saved/
    assert_select "input[name='preferences[ship_approved]'][checked]", 0, "the saved state, not what was posted before"
    assert_select "input[name='preferences[ship_reminder]'][checked]", 1
    assert_select "a.skip-link", 0
    assert_not Notifications::Preferences.visible_settings(@user.reload).fetch("ship_approved")
    assert_nil flash[:notice], "no toast: the pop-up says it itself"
    get settings_path
    assert_select ".flash--notice", 0
  end

  test "saving the profile from inside the pop-up draws it again with Saved and the new name" do
    sign_in_as @user
    patch settings_profile_path, params: { profile_name: "  Cool   Kid ", use_slack: "1", user: { pace_minutes: 30 } }, headers: { "Turbo-Frame" => "settings_profile" }
    assert_response :success
    assert_select "turbo-frame#settings_profile section#profile", 1
    assert_select "#profile .settings-saved", text: /Saved. Other players see you as Cool Kid/
    assert_select "#profile input[name=profile_name][value='Cool Kid']", 1
    assert_equal "Cool Kid", @user.reload.profile_name
    assert_equal 30, @user.pace_minutes
  end

  test "a refused name shows its error inside the frame, with the typed text, and saves nothing" do
    sign_in_as @user
    patch settings_profile_path, params: { profile_name: "evil.com" }, headers: { "Turbo-Frame" => "settings_profile" }
    assert_response :unprocessable_content
    assert_select "turbo-frame#settings_profile #profile-errors[data-controller=focus-errors] [role=alert]", /Display name/
    assert_select "#profile_name[aria-invalid=true][value='evil.com']", 1
    assert_select "p#profile-name-error.field__error", /web address/
    assert_select ".settings-saved", 0
    assert_nil @user.reload.profile_name
  end

  test "the page's own saves still redirect with the flash" do
    sign_in_as @user
    patch settings_notifications_path, params: { preferences: { ship_approved: "0" } }
    assert_redirected_to settings_path(anchor: "notifications")
    assert_equal "Saved. Your message settings are up to date.", flash[:notice]
    patch settings_profile_path, params: { profile_name: "Plain" }
    assert_redirected_to settings_path(anchor: "profile")
    assert_match(/Saved/, flash[:notice])
  end

  test "Hackatime in the pop-up: connecting breaks out of the frame, disconnecting draws the section again" do
    connect_hackatime(@user, last_synced_at: 3.hours.ago)
    sign_in_as @user
    get settings_path, headers: FRAME
    assert_select "#hackatime .hackatime__status", text: "Connected"
    assert_select "#hackatime form[action='#{hackatime_path}'][data-turbo-confirm]", 1, "disconnecting stays in the frame (and asks first)"

    @user.hackatime_connection.update!(needs_reconnect: true)
    get settings_path, headers: FRAME
    assert_select "#hackatime form[action='/auth/hackatime'][method=post][data-turbo=false]", 1, "reconnecting leaves the pop-up for the Hackatime sign-in"

    delete hackatime_path, headers: { "Turbo-Frame" => "settings_hackatime" }
    assert_response :success
    assert_nil @user.reload.hackatime_connection
    assert_select "turbo-frame#settings_hackatime #hackatime .hackatime__status", text: "Not connected"
    assert_select "#hackatime .settings-saved", text: /Hackatime disconnected/
    assert_select "#hackatime form[action='/auth/hackatime'][data-turbo=false] button", text: "Connect Hackatime"
  end

  test "a plain disconnect still redirects with the flash" do
    connect_hackatime(@user)
    sign_in_as @user
    delete hackatime_path
    assert_redirected_to settings_path(anchor: "hackatime")
    assert_equal "Hackatime disconnected.", flash[:notice]
  end

  test "the Back to your project link leaves the pop-up for the full page" do
    sign_in_as @user
    get settings_path(back: "link"), headers: FRAME
    assert_select "#hackatime a.btn--primary[href='#{link_projects_path}'][data-turbo-frame='_top']", 1
    get settings_path(back: "link")
    assert_select "#hackatime a.btn--primary[href='#{link_projects_path}']:not([data-turbo-frame])", 1
  end
end
