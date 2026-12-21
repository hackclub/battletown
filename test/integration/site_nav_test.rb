require "test_helper"
require_relative "../support/profiles_helper"

# The site has no header on any page. The way around it is the footer's "Your account" links (Dashboard, Armoury, Your orders once there is
# an order, Settings, Give feedback while flag `nps` is on (test/integration/feedback_test.rb), Admin for staff, Sign out) on every page with a footer, and the settings gear menu on the two pages that have none
# (the dashboard and the Armoury have no footer). The gear's real-browser behaviour is in
# test/system/account_menu_test.rb.
class SiteNavTest < ActionDispatch::IntegrationTest
  include ProfilesHelper

  # Signing in leaves Slack unlinked; link it after, so the gear's "Join Hack Club's Slack" item (shown only while it is not; test/integration/project_entry_test.rb) is not one more item in these lists.
  def sign_in_as(user)
    super
    user.update_columns(slack_id: "USLACKLINKED")
  end

  teardown do
    reset_omniauth
    ENV.delete("ADMIN_HCA_UIDS")
  end

  def footer_links = css_select("footer nav[aria-label='Your account'] a, footer nav[aria-label='Your account'] button").map { |item| item.text.strip }

  def menu_items = css_select(".account-menu [role=menuitem]").map { |item| item.text.strip }

  def make_admin(user) = ENV["ADMIN_HCA_UIDS"] = user.hca_uid

  def place_order(user) = Order.create!(user: user, prize_key: "signup_sticker", prize_name: "Sticker", coins: 0, kind: "signup_sticker", idempotency_key: "nav-1")

  def assert_no_header(path)
    get path
    assert_response :success, path
    assert_select "header.site-header, .site-header", 0, "#{path} still has the site header"
    assert_select "nav[aria-label=Main]", 0, "#{path} still has the Main nav"
    assert_select "main#main", 1
    assert_select "body > a.skip-link[href='#main']", 1
  end

  test "no signed-out page has a header" do
    [ root_path, onboarding_step_path("age"), coding_time_docs_path ].each { |path| assert_no_header(path) }
    get "/definitely-not-a-page"
    assert_response :not_found
    assert_select ".site-header", 0
  end

  test "no signed-in player page has a header, from the dashboard to the settings and the orders" do
    me = users(:onboarded)
    place_order(me)
    sign_in_as me
    paths = [ dashboard_path, your_orders_path, shop_path, settings_path, projects_path, player_path(me.public_slug) ]
    paths.each do |path|
      get path
      follow_redirect! while response.redirect? # a flagged-off page redirects somewhere that renders the layout
      assert_response :success, path
      assert_select "header.site-header, .site-header", 0, "#{path} still has the site header"
      assert_select "nav[aria-label=Main]", 0, path
    end
  end

  test "no admin page has a header either, and staff still reach the admin dashboard and get back out of it" do
    me = users(:onboarded)
    make_admin(me)
    sign_in_as me
    [ admin_root_path, admin_users_path, admin_orders_path, admin_ships_path, admin_bosses_path, admin_shop_items_path ].each do |path|
      assert_no_header(path)
      assert_select "footer .admin-only a[href='#{admin_root_path}']", text: "Admin", count: 1, message: path
      assert_select "footer a[href='#{dashboard_path}']", text: "Dashboard", count: 1
    end
    get admin_users_path
    assert_select "nav.admin-nav a[href='#{admin_root_path}']", text: "Dashboard"
    assert_select ".admin-back", 0
  end

  test "an onboarded player's footer has Dashboard, Armoury, Settings and Sign out, in that order, in one labelled landmark" do
    sign_in_as users(:onboarded)
    get settings_path
    assert_select "footer nav[aria-label='Your account']", 1
    assert_equal [ "Dashboard", "Projects", "Armoury", "Settings", "Sign out" ], footer_links
    assert_select "footer a[href='#{dashboard_path}']", text: "Dashboard", count: 1
    assert_select "footer a[href='#{shop_path}']", text: "Armoury", count: 1
    assert_select "footer a[href='#{settings_path}']", text: "Settings", count: 1
    assert_select "footer form[action='#{logout_path}'][method=post] button.site-footer__signout", text: "Sign out", count: 1
    assert_select "footer form[action='#{logout_path}'] input[name=_method][value=delete]", 1
    assert_select "footer nav[aria-label=Legal] a", 4, "the legal links are still there, under the account ones"
    assert_select "footer .admin-only", 0, "Admin is for admins"
  end

  test "every page with a footer has them: settings, the projects list and a player page" do
    me = users(:onboarded)
    sign_in_as me
    [ settings_path, projects_path, player_path(me.public_slug) ].each do |path|
      get path
      assert_response :success, path
      assert_equal [ "Dashboard", "Projects", "Armoury", "Settings", "Sign out" ], footer_links, path
    end
  end

  test "Your orders is in the footer once the player has an order, and not before" do
    me = users(:onboarded)
    sign_in_as me
    get settings_path
    assert_not_includes footer_links, "Your orders"
    place_order(me)
    get settings_path
    assert_equal [ "Dashboard", "Projects", "Armoury", "Your orders", "Settings", "Sign out" ], footer_links
    assert_select "footer a[href='#{your_orders_path}']:not([data-turbo-frame])", text: "Your orders", count: 1, message: "the orders pop-up on the dashboard"
  end

  test "Sign out in the footer ends the session" do
    sign_in_as users(:onboarded)
    get settings_path
    assert_response :success
    delete logout_path
    assert_response :redirect
    get dashboard_path
    assert_redirected_to root_path
    get root_path
    assert_select "nav[aria-label='Your account']", 0
    assert_select ".account-menu", 0
  end

  test "the page you are on is marked with aria-current in the footer, one at a time" do
    me = users(:onboarded)
    place_order(me)
    sign_in_as me
    order = Order.find_by!(user: me)
    # An order's own page sits under /shop/orders, so there "Your orders" (the pop-up on the dashboard) is the current section.
    { settings_path => "Settings", order_path(order) => "Your orders" }.each do |path, label|
      get path
      assert_select "footer nav[aria-label='Your account'] a[aria-current=page]", count: 1, text: label
      assert_select "[aria-current=page]", 1, path
    end
    get player_path(me.public_slug)
    assert_select "[aria-current]", 0, "a profile page is not one of the footer's pages"
  end

  test "someone still onboarding gets Sign out and nothing else (no dashboard or settings to open yet)" do
    sign_in_as users(:new_user)
    get root_path # a page they can open before onboarding (settings and the rest send them back to the flow)
    assert_response :success
    assert_equal [ "Sign out" ], footer_links
    assert_select "footer a[href='#{dashboard_path}'], footer a[href='#{shop_path}'], footer a[href='#{settings_path}']", 0
  end

  test "staff reach Admin from the footer, as the orange admin-only chip, between Settings and Sign out" do
    me = users(:onboarded)
    make_admin(me)
    sign_in_as me
    get settings_path
    assert_equal [ "Dashboard", "Projects", "Armoury", "Settings", "Admin", "Sign out" ], footer_links
    assert_select "footer .admin-only a[href='#{admin_root_path}']", text: "Admin", count: 1
    get admin_root_path
    assert_select "footer a[aria-current=page]", text: "Admin"
  end

  test "an admin who is not onboarded yet can still reach Admin, and sign out" do
    me = users(:new_user)
    make_admin(me)
    sign_in_as me
    get root_path
    assert_equal [ "Admin", "Sign out" ], footer_links
  end

  test "ordinary players and signed-out visitors never see an Admin link" do
    sign_in_as users(:onboarded)
    [ settings_path, shop_path, dashboard_path ].each do |path|
      get path
      assert_select "a[href='#{admin_root_path}']", 0, path
    end
    delete logout_path
    get root_path
    assert_select "a[href='#{admin_root_path}']", 0
  end

  test "the dashboard has no footer: the stage is the page, and its settings gear holds Projects, Settings, How it works and Sign out" do
    sign_in_as users(:onboarded)
    get dashboard_path
    assert_response :success
    assert_select "footer", 0
    assert_select ".stage > .stage__gear details.account-menu.account-menu--gear > summary.account-menu__button--gear[aria-label='Settings and account menu'][aria-haspopup=menu]", 1
    assert_select ".account-menu__gear[aria-hidden=true]", 1
    assert_equal [ "Projects", "Settings", "How it works", "Sign out" ], menu_items
    assert_select ".account-menu form[action='#{logout_path}'][method=post] button[role=menuitem]", text: "Sign out", count: 1
    assert_select ".account-menu a[role=menuitem][href='#{profile_path}']", 0
    assert_select ".account-menu a[href='#{admin_root_path}']", 0, "Admin is for admins"
    assert_select ".stage__prize-area div.stage__coins", 1, "the coin tag is plain information"
    assert_select ".stage__coins a", 0, "the coin tag is not a link: the prize is the way into the Armoury"
  end

  test "the Armoury keeps its own top row, with the gear menu, and no footer, as on the dashboard" do
    sign_in_as users(:onboarded)
    get shop_path
    assert_response :success
    assert_select "h1", text: "Change goal", count: 1
    assert_select ".shop-hud div.stage__coins", 1
    assert_select ".shop-hud .stage__coins a", 0, "the coin tag is plain information, not a link"
    assert_select ".shop-hud a.shop-hud__back[href='#{dashboard_path}']", 1
    assert_select ".shop-hud details.account-menu.account-menu--gear > summary.account-menu__button--gear", 1
    assert_equal [ "Dashboard", "Projects", "Settings", "How it works", "Sign out" ], menu_items
    assert_select ".account-menu a[href='#{dashboard_path}']", text: "Dashboard", count: 1
    assert_select "footer", 0
  end

  test "an admin's gear menu has Admin and Staff: add time between Settings and Sign out, on the dashboard and the Armoury" do
    me = users(:onboarded)
    make_admin(me)
    sign_in_as me
    get dashboard_path
    assert_equal [ "Projects", "Settings", "How it works", "Admin", "Staff: add time", "Sign out" ], menu_items
    get shop_path
    assert_equal [ "Dashboard", "Projects", "Settings", "How it works", "Admin", "Staff: add time", "Sign out" ], menu_items
  end

  test "Your orders is in the gear menu only once the player has an order" do
    me = users(:onboarded)
    sign_in_as me
    [ shop_path, dashboard_path ].each do |path|
      get path
      assert_not_includes menu_items, "Your orders", "no order yet on #{path}"
    end
    place_order(me)
    get shop_path
    assert_equal [ "Dashboard", "Projects", "Your orders", "Settings", "How it works", "Sign out" ], menu_items
    assert_select ".account-menu a[href='#{orders_path}'][data-turbo-frame=orders]", text: "Your orders", count: 1
    get dashboard_path
    assert_equal [ "Projects", "Your orders", "Settings", "How it works", "Sign out" ], menu_items
    assert_select ".account-menu a[href='#{orders_path}'][data-turbo-frame=orders]", text: "Your orders", count: 1
  end

  test "the gear menu says who you are signed in as, escaped" do
    me = users(:onboarded)
    me.update!(profile_name: "O'Brien-Smith")
    sign_in_as me
    get dashboard_path
    assert_select ".account-menu__name", text: "O'Brien-Smith"
    assert_includes response.body, "O&#39;Brien-Smith"

    html = ApplicationController.render(partial: "layouts/account_menu", locals: { name: "<img src=x onerror=alert(1)>" })
    assert_no_match(/<img src=x/, html)
    assert_includes html, "&lt;img src=x onerror=alert(1)&gt;"
  end

  test "the gear menu only asks the database for the name row, never the picture bytes" do
    me = users(:onboarded)
    bytes = (+"RIFF" << "WEBPfakepicture").b
    SlackProfile.create!(user_id: me.id, display_name: "Slacky", use_name: false, use_picture: true, picture: bytes,
                         picture_sha256: Digest::SHA256.hexdigest(bytes), picture_bytes: bytes.bytesize, status: "ok")
    sign_in_as me
    statements = []
    callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].match?(/slack_profiles/i) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get dashboard_path }
    assert_predicate statements, :any?
    assert statements.none? { |sql| sql.match?(/"slack_profiles"\."picture"|slack_profiles\.\*|"slack_profiles"\.\*/) }, statements.inspect
  end

  test "there is no Profile link anywhere in the account links (a deliberate choice), and /profile still goes to your own page" do
    me = users(:onboarded)
    sign_in_as me
    get settings_path
    assert_select "footer a[href='#{profile_path}']", 0
    get profile_path
    assert_redirected_to player_path(me.public_slug)
  end

  test "signed-out pages are otherwise unchanged: the legal footer only, no account links, no Sign in without an alert" do
    get root_path
    assert_select "footer nav[aria-label=Legal] a", 4
    assert_select "footer nav[aria-label='Your account']", 0
    assert_select "form[action='/auth/hack_club'], form[action='#{logout_path}']", 0
    assert_select ".hero form[action='#{signup_leads_path}']", 1
  end

  test "a visitor sent home by a sign-in-to-continue alert still gets a Sign in button, inside the alert" do
    get dashboard_path
    follow_redirect!
    assert_select ".toast[data-category='error'] form[action='/auth/hack_club'] button", text: "Sign in", count: 1
  end

  test "people still onboarding see the progress strip as the top of the page: no header, no footer, no account links" do
    sign_in_as users(:new_user)
    get onboarding_path
    follow_redirect!
    assert_select ".site-header", 0
    assert_select "footer", 0
    assert_select "nav[aria-label='Your account']", 0
  end

  test "the skip link is still first, and the footer's legal links are intact" do
    sign_in_as users(:onboarded)
    get settings_path
    assert_select "body > a.skip-link[href='#main']"
    assert_select "main#main"
    assert_select "footer nav[aria-label=Legal] a[href='https://hackclub.com/privacy-and-terms/']", 1
  end
end
