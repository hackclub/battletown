require "test_helper"
require_relative "../support/profiles_helper"

# The signed-in header: one labelled landmark with three plain links (Dashboard, Projects, Armoury) and, at the top right, the account
# menu: a round picture button that opens Profile, Settings and Sign out. A native <details>, so it needs no JavaScript to open (the
# real-browser behaviour is in test/system/account_menu_test.rb). The current page is marked for screen readers.
class HeaderNavTest < ActionDispatch::IntegrationTest
  include ProfilesHelper

  teardown { reset_omniauth }

  def nav_links = css_select("nav[aria-label=Main] > a").map { |link| [ link.text.strip, link["href"] ] }

  def menu_items = css_select(".account-menu [role=menuitem]").map { |item| item.text.strip }

  def slack_picture!(user, color: 0x5a)
    bytes = (+"RIFF" << "WEBPfakepicture#{color}").b
    SlackProfile.create!(user_id: user.id, display_name: "Slacky", use_name: false, use_picture: true, picture: bytes,
                         picture_sha256: Digest::SHA256.hexdigest(bytes), picture_bytes: bytes.bytesize, status: "ok")
  end

  test "onboarded people get exactly Dashboard and Armoury in the bar (no Projects tab for now), in that order, inside a labelled Main landmark" do
    sign_in_as users(:onboarded)
    get settings_path
    assert_select "nav[aria-label=Main]", 1
    assert_equal [ [ "Dashboard", dashboard_path ], [ "Armoury", shop_path ] ], nav_links
    assert_select "nav[aria-label=Main] > *", 2, "nothing in the nav but the two links"
  end

  test "the Armoury has no site header: the coin tag is plain information and the gear menu has a Dashboard item" do
    sign_in_as users(:onboarded)
    get shop_path
    assert_response :success
    assert_select "header.site-header", 0
    assert_select "nav[aria-label=Main]", 0
    assert_select ".site-header__account", 0
    assert_select "h1", text: "Change goal", count: 1
    assert_select ".shop-hud div.stage__coins", 1
    assert_select ".shop-hud .stage__coins a", 0
    assert_select ".shop-hud details.account-menu.account-menu--gear > summary.account-menu__button--gear", 1
    assert_equal [ "Dashboard", "Settings", "Sign out" ], menu_items
    assert_select ".account-menu a[href='#{dashboard_path}']", text: "Dashboard", count: 1
  end

  test "an admin's gear menu in the Armoury has Admin between Settings and Sign out" do
    me = users(:onboarded)
    original = ENV["ADMIN_HCA_UIDS"]
    ENV["ADMIN_HCA_UIDS"] = me.hca_uid
    sign_in_as me
    get shop_path
    assert_equal [ "Dashboard", "Settings", "Admin", "Sign out" ], menu_items
  ensure
    original.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = original
  end

  test "Your orders is in the account menu only once the player has an order (the gear menu and the header menu alike)" do
    me = users(:onboarded)
    sign_in_as me
    [ shop_path, dashboard_path, settings_path ].each do |path|
      get path
      assert_not_includes menu_items, "Your orders", "no order yet on #{path}"
    end

    Order.create!(user: me, prize_key: "signup_sticker", prize_name: "Sticker", coins: 0, kind: "signup_sticker", idempotency_key: "nav-1")
    get shop_path
    assert_equal [ "Dashboard", "Your orders", "Settings", "Sign out" ], menu_items
    assert_select ".account-menu a[href='#{orders_path}']", text: "Your orders", count: 1
    get dashboard_path
    assert_equal [ "Your orders", "Settings", "Sign out" ], menu_items
    get settings_path
    assert_includes menu_items, "Your orders"
  end

  test "the dashboard has no top bar: the stage is the page, and the account menu is a settings gear in its corner" do
    sign_in_as users(:onboarded)
    get dashboard_path
    assert_response :success
    assert_select "header.site-header", 0
    assert_select "nav[aria-label=Main]", 0
    assert_select ".stage > .stage__gear details.account-menu.account-menu--gear > summary.account-menu__button--gear[aria-label='Settings and account menu'][aria-haspopup=menu]", 1
    assert_select ".account-menu__gear[aria-hidden=true]", 1
    assert_equal [ "Settings", "Sign out" ], menu_items
    assert_select ".account-menu form[action='#{logout_path}']", 1
    assert_select ".account-menu a[href='#{admin_root_path}']", 0, "Admin is for admins"
  end

  test "an admin's gear menu has Admin between Settings and Sign out" do
    me = users(:onboarded)
    original = ENV["ADMIN_HCA_UIDS"]
    ENV["ADMIN_HCA_UIDS"] = me.hca_uid
    sign_in_as me
    get dashboard_path
    assert_equal [ "Settings", "Admin", "Sign out" ], menu_items
    assert_select ".account-menu a[href='#{admin_root_path}']", 1
  ensure
    original.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = original
  end

  test "Settings and Sign out are gone from the bar and live in the account menu (no Profile item for now), in that order" do
    sign_in_as users(:onboarded)
    get settings_path
    assert_select "nav[aria-label=Main] a[href='#{profile_path}'], nav[aria-label=Main] a[href='#{settings_path}'], nav[aria-label=Main] form", 0
    assert_select "header > .container > .site-header__account details.account-menu", 1
    assert_equal [ "Settings", "Sign out" ], menu_items
    assert_select ".account-menu a[role=menuitem][href='#{profile_path}']", 0
    assert_select ".account-menu a[role=menuitem][href='#{settings_path}']", text: "Settings", count: 1
    assert_select ".account-menu form[action='#{logout_path}'][method=post] button[role=menuitem]", text: "Sign out", count: 1
    assert_select ".account-menu form input[name=_method][value=delete]", 1
    assert_select "header > .container > .site-header__account details.account-menu:last-child", 1, "the menu is the last thing in the header, top right"
  end

  test "the account button says what it is and exposes its popup; open state is the details element's own" do
    sign_in_as users(:onboarded)
    get settings_path
    assert_select "details.account-menu > summary.account-menu__button[aria-label='Your account menu'][aria-haspopup=menu]", 1
    assert_select "details.account-menu[open]", 0, "closed until opened"
    assert_select "details.account-menu summary[aria-expanded]", 0, "aria-expanded is kept by the controller, so it is never stale without JavaScript"
    assert_select "details.account-menu[data-controller=account-menu]", 1
    assert_select "summary.account-menu__button[title='Account menu']", 1, "a hover tip for the mouse; the badge on the picture is drawn in account_menu.css"
    assert_select "details.account-menu[data-action~='pointerdown->account-menu#pointerdown']", 1
    assert_select "details.account-menu summary > span.avatar[aria-hidden=true]", 1, "the picture is decorative: the button's name is its label"
    assert_select ".account-menu [role=menu][aria-label='Your account']", 1
    assert_select ".account-menu__panel"
  end

  test "there is no Projects dropdown, no Ships link, no old Shop label and no Hackatime or notification link in the bar" do
    sign_in_as users(:onboarded)
    get settings_path
    assert_select "header details", 1, "the account menu is the only menu"
    assert_select "header a[href='#{hackatime_path}'], header a[href='#{settings_notifications_path}']", 0
    assert_select "header nav a", text: /\A\s*(Shop|Ships|Profile|Settings|Hackatime|Notifications)\s*\z/, count: 0
  end

  test "the avatar is the generated initial on a colour without a Slack picture" do
    me = users(:onboarded)
    me.update!(profile_name: "Maya")
    sign_in_as me
    get settings_path
    tone = Profiles::Presenter.tone_for(me.public_slug)
    assert_select ".account-menu__button .avatar.avatar--tone-#{tone}", text: "M"
    assert_select ".account-menu__button img", 0
  end

  test "the avatar is the player's own Slack picture (this app's copy, never Slack's address) when they have one and use it" do
    me = users(:onboarded)
    slack_picture!(me)
    sign_in_as me
    get settings_path
    version = SlackProfile.picture_version(me.id)
    assert_select ".account-menu__button img.avatar__img[alt='']", 1
    assert_select ".account-menu__button img.avatar__img[src=?]", player_avatar_path(me.public_slug, v: version)
    assert_no_match(/slack-edge|slack\.com/, css_select(".account-menu").to_s)
    src = css_select(".account-menu__button img").first["src"]
    get src
    assert_response :success
    assert_equal "image/webp", response.media_type
  end

  test "a player who turned the Slack picture off keeps the generated avatar, and the menu shows the name everyone sees" do
    me = users(:onboarded)
    slack_picture!(me)
    SlackProfile.where(user_id: me.id).update_all(use_picture: false, use_name: true)
    sign_in_as me
    get settings_path
    assert_select ".account-menu__button img", 0
    assert_select ".account-menu__button .avatar", text: me.public_name.first.upcase
    assert_select ".account-menu__name", text: me.public_name
  end

  test "the shown name is escaped (an apostrophe in a real page, markup in the partial)" do
    me = users(:onboarded)
    me.update!(profile_name: "O'Brien-Smith")
    sign_in_as me
    get settings_path
    assert_select ".account-menu__name", text: "O'Brien-Smith"
    assert_includes response.body, "O&#39;Brien-Smith"

    player = ProfilesHelper::AccountMenuPlayer.new(name: "<img src=x onerror=alert(1)>", initial: "<", tone: 1, avatar_url: nil, slug: "abc")
    html = ApplicationController.render(partial: "layouts/account_menu", locals: { player: player })
    assert_no_match(/<img src=x/, html)
    assert_includes html, "&lt;img src=x onerror=alert(1)&gt;"
  end

  test "the menu only asks the database for the name and picture row, never the picture bytes" do
    me = users(:onboarded)
    slack_picture!(me)
    sign_in_as me
    statements = []
    callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].match?(/slack_profiles/i) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get settings_path }
    assert_predicate statements, :any?
    assert statements.none? { |sql| sql.match?(/"slack_profiles"\."picture"|slack_profiles\.\*|"slack_profiles"\.\*/) }, statements.inspect
  end

  test "Sign out in the menu ends the session" do
    sign_in_as users(:onboarded)
    get settings_path
    assert_response :success
    delete logout_path
    assert_response :redirect
    get dashboard_path
    assert_redirected_to root_path
    get root_path
    assert_select ".account-menu", 0
  end

  test "the account menu has no Profile item, and /profile still goes to your own page by its address" do
    me = users(:onboarded)
    sign_in_as me
    get settings_path
    assert_select ".account-menu a[href='#{profile_path}']", 0
    get profile_path
    assert_redirected_to player_path(me.public_slug)
  end

  test "the current page is marked with aria-current, and only one place at a time" do
    me = users(:onboarded)
    sign_in_as me
    { orders_path => "Armoury" }.each do |path, label|
      get path
      assert_response :success, path
      assert_select "nav[aria-label=Main] a[aria-current=page]", count: 1, text: label
      assert_select "nav[aria-label=Main] a.is-current", count: 1, text: label
      assert_select ".account-menu [aria-current]", 0, "the account menu is not current on #{path}"
      assert_select "[aria-current=page]", 1, path
    end
    { settings_path => "Settings" }.each do |path, item|
      get path
      assert_response :success, path
      assert_select "nav[aria-label=Main] a[aria-current]", 0, path
      assert_select "summary.account-menu__button[aria-current=page].is-current", 1, path
      assert_select ".account-menu a[aria-current=page]", count: 1, text: item
      assert_select "[aria-current=page]", 2, "the button and its item, nothing else on #{path}"
    end
  end

  test "there is no Projects tab, on any page" do
    sign_in_as users(:onboarded)
    [ settings_path, orders_path ].each do |path|
      get path
      assert_select "nav[aria-label=Main] a[href=?]", projects_path, 0
    end
  end

  test "Profile is current on your own player page but not on someone else's, and Settings on the old Hackatime and notification addresses once they redirect" do
    owner = make_player("navplayer", name: "Navy")
    me = users(:onboarded)
    me.update!(profile_name: "Me")
    sign_in_as me
    get player_path(owner.public_slug)
    assert_response :success
    assert_select "[aria-current]", 0
    assert_select ".is-current", 0

    get player_path(me.public_slug)
    assert_response :success
    assert_select ".account-menu a", text: "Profile", count: 0

    get hackatime_path
    assert_redirected_to settings_path(anchor: "hackatime")
    follow_redirect!
    assert_select ".account-menu a[aria-current=page]", count: 1, text: "Settings"

    get settings_notifications_path
    assert_redirected_to settings_path(anchor: "notifications")
  end

  test "your orders belong to the Armoury, so that link is the current one there" do
    sign_in_as users(:onboarded)
    get orders_path
    assert_response :success
    assert_select "header [aria-current=page]", count: 1, text: "Armoury"
    assert_select "nav[aria-label=Main] a", 2
  end

  test "Sign out stays outside the Main landmark and the skip link is still first" do
    sign_in_as users(:onboarded)
    get settings_path
    assert_select "nav[aria-label=Main] form", 0
    assert_select ".site-header__account form[action='#{logout_path}']", 1
    assert_select "body > a.skip-link[href='#main']"
    assert_select "main#main"
  end

  test "the brand link is named Battletown once: a decorative logo plus visually hidden text" do
    sign_in_as users(:onboarded)
    get settings_path
    assert_select "header a.site-header__brand[href='#{root_path}']" do
      assert_select "img.site-header__logo[alt='']", 1
      assert_select "span.visually-hidden", "Battletown"
    end
    assert_select "header nav", 1

    get settings_path
    assert_select "footer nav[aria-label=Legal]", 1
    assert_select "footer nav[aria-label=Legal] a[href='https://hackclub.com/privacy-and-terms/']", 1
  end

  test "signed-out visitors get the header they always had: no Main nav, no account menu" do
    get root_path
    assert_select "nav[aria-label=Main]", 0
    assert_select "header details, header summary, .account-menu", 0
    assert_select ".site-header__account form[action='#{logout_path}']", 0
  end

  test "people still onboarding get no Main nav and no account menu, just the Sign out button" do
    sign_in_as users(:new_user)
    get onboarding_path
    follow_redirect!
    assert_select "nav[aria-label=Main]", 0
    assert_select ".site-header", 0 # the onboarding strip is the top: no site header, so no account menu either
  end
end
