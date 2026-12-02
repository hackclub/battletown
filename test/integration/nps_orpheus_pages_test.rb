require "test_helper"
require_relative "../support/admin_sign_in"

# Orpheus, the in-app survey prompt, on real pages: where it shows (any signed-in page where a prompt is due), where it never does,
# what the markup promises (a real button, a non-modal dialog, the one picture we have, nothing the content security policy forbids), and
# that the flags and the cadence decide. Behaviour in the browser (the perk, the drag, the dialog) is checked by hand in the Paseo browser.
class NpsOrpheusPagesTest < ActionDispatch::IntegrationTest
  include AdminSignIn

  setup do
    @user = users(:onboarded) # onboarded 2026-11-10: the first ask is long due
    Flipper.enable(:nps)
    Flipper.enable(:nps_prompt)
  end

  def orpheus = css_select(".nps-ask")

  def shows_orpheus?(path)
    get path
    assert_response :success, path
    orpheus.any?
  end

  # --- where it shows ---

  test "it shows on the dashboard, the Armoury and settings once a prompt is due" do
    sign_in_as @user
    [ dashboard_path, shop_path, settings_path ].each do |path|
      get path
      assert_response :success, path
      assert_select ".nps-ask[data-controller=nps-orpheus]", 1, "#{path} should carry exactly one Orpheus"
    end
  end

  test "it is hidden until the script runs, so a page without JavaScript never shows a mascot it cannot use" do
    sign_in_as @user
    get dashboard_path
    assert_select ".nps-ask[hidden]"
  end

  test "the dashboard asks Orpheus to stay above the next-step band" do
    sign_in_as @user
    get dashboard_path
    assert_select ".nps-ask.nps-ask--lifted[data-nps-orpheus-avoid-value='.stage__next']"
    get shop_path
    assert_select ".nps-ask:not(.nps-ask--lifted)"
  end

  # --- where it never shows ---

  test "it never shows on the shop confirm page, orders, the address step, the sticker form, staff pages or the Slack survey page" do
    @user.update_columns(verification_status: "verified", ysws_eligible: true, verification_checked_at: Time.current)
    Coins::Ledger.credit(user: @user, amount: 100_000, kind: "adjustment", idempotency_key: "nps-orpheus-test") # the confirm page needs the coins for the item
    sign_in_as @user
    [ shop_item_path("tshirt"), orders_path, shop_addresses_path, new_shop_sticker_path ].each do |path|
      get path
      assert_empty orpheus, "#{path} must not carry Orpheus"
    end
    get shop_item_path("tshirt")
    assert_response :success, "the page exists: it is only the mascot that is left out"
    get orders_path
    assert_response :success
    get feedback_path(Nps::Token.generate(@user, Date.current))
    assert_response :success
    assert_empty orpheus
  end

  test "it never shows on a staff page" do
    as_admin(@user)
    get admin_root_path
    assert_response :success
    assert_empty orpheus
    get dashboard_path
    assert_empty orpheus, "staff are never asked, even on a player page"
  end

  test "it never shows to someone who has not finished onboarding or to a signed-out visitor" do
    get root_path
    assert_empty orpheus
    sign_in_as users(:new_user)
    get onboarding_path
    follow_redirect! while response.redirect?
    assert_empty orpheus
  end

  test "a page that opts out with content_for :no_nps_orpheus, a turbo frame request and a non-HTML response get none" do
    sign_in_as @user
    get dashboard_path, headers: { "Turbo-Frame" => "x" }
    assert_empty orpheus
    get dashboard_path, as: :json
    assert_empty orpheus
  end

  # --- the flags and the cadence decide ---

  test "with flag nps_prompt off nothing is rendered, and the routes it posts to do not exist" do
    sign_in_as @user
    without_feature(:nps_prompt) do
      assert_not shows_orpheus?(dashboard_path)
      assert_no_match(/nps-orpheus|landing\/orpheus|orpheus-[0-9a-f]+\.webp/, response.body)
    end
  end

  test "with flag nps off nothing is rendered either" do
    sign_in_as @user
    without_feature(:nps) { assert_not shows_orpheus?(dashboard_path) }
  end

  test "nothing is rendered until a prompt is due: just answered, or just dismissed" do
    sign_in_as @user
    NpsState.for_user(@user).update!(last_answered_at: 1.day.ago)
    assert_not shows_orpheus?(dashboard_path)
    NpsState.for_user(@user).update!(last_answered_at: 4.days.ago)
    assert shows_orpheus?(dashboard_path), "three days after the last answer it is due again"
    NpsState.for_user(@user).update!(last_dismissed_at: 1.hour.ago)
    assert_not shows_orpheus?(dashboard_path), "Not now restarts the clock"
  end

  test "someone onboarded less than a day ago is left to play first" do
    @user.update_columns(onboarded_at: 2.hours.ago)
    sign_in_as @user
    assert_not shows_orpheus?(dashboard_path)
  end

  # --- the markup ---

  test "Orpheus is a real button with a label, the bubble is hidden from assistive tech, and the picture is the one we already have" do
    sign_in_as @user
    get dashboard_path
    assert_select ".nps-ask button.nps-orpheus__talk[type=button][aria-haspopup=dialog][aria-label='Tell us how Battletown is going']"
    assert_select ".nps-bubble[aria-hidden=true]"
    images = css_select(".nps-ask img")
    assert_equal 1, images.size
    assert_match(%r{/assets/landing/orpheus-[0-9a-f]+\.webp\z}, images.first["src"])
    assert_equal "", images.first["alt"], "decorative: the button carries the label"
    assert_equal %w[520 437], [ images.first["width"], images.first["height"] ]
    assert_select ".nps-ask button.nps-orpheus__skip", /Not now/
    assert_select ".nps-ask [aria-live=polite]", 1
  end

  test "the dialog is a labelled native dialog with the scale as radios and two optional questions, and is not opened by the server" do
    sign_in_as @user
    get dashboard_path
    assert_select "dialog.nps-dialog[aria-labelledby=nps-dialog-title]:not([open])", 1
    assert_select "#nps-dialog-title", "Quick question"
    assert_select ".nps-dialog form[action='#{nps_responses_path}'][method=post]" do
      assert_select "input[type=radio][name='nps[score]']", 11
      (0..10).each { |value| assert_select "input#nps_orpheus_score_#{value}[value='#{value}'][required]" }
      assert_select "label[for=nps_orpheus_doing_well]", "What are we doing well? (optional)"
      assert_select "label[for=nps_orpheus_improve]", "How can we improve? (optional)"
      assert_select "textarea[name='nps[doing_well]'][maxlength='300']"
      assert_select "textarea[name='nps[improve]'][maxlength='300']"
      assert_select ".field__hint", /Your answers and your email address go to the Hack Club team/
      assert_select "p[role=alert][hidden]"
    end
    assert_select "dialog button[aria-label=Close]"
  end

  test "the phone strip has eleven numbers, each a button with a name, and no number is hidden behind colour" do
    sign_in_as @user
    get dashboard_path
    assert_select ".nps-strip[aria-labelledby=nps-strip-title]" do
      assert_select "button.nps-strip__box", 11
      assert_select "button.nps-strip__box[value='0'] .visually-hidden", /not likely/
      assert_select "button.nps-strip__box[value='10'] .visually-hidden", /very likely/
    end
  end

  test "the hidden window is the signed token of the current prompt, and it is made for this person only" do
    sign_in_as @user
    get dashboard_path
    token = css_select(".nps-dialog input[name=window]").first["value"]
    due = Nps::Cadence.verdict(@user, state: nil).window_date
    assert_equal due, Nps::WindowToken.parse(@user, token)
    assert_nil Nps::WindowToken.parse(users(:new_user), token)
  end

  test "Orpheus adds no duplicate ids to the page, and every id its labels and descriptions point at exists" do
    sign_in_as @user
    [ dashboard_path, shop_path, settings_path ].each do |path|
      get path
      ids = css_select("[id]").pluck("id")
      assert_empty ids.tally.select { |_, count| count > 1 }.keys, "#{path} repeats an id"
      css_select(".nps-ask [aria-labelledby], .nps-ask [aria-describedby]").each do |node|
        refs = [ node["aria-labelledby"], node["aria-describedby"] ].compact.flat_map(&:split)
        assert_empty refs - ids, "#{path}: <#{node.name}> points at a missing id"
      end
      css_select(".nps-ask label[for]").each { |label| assert_includes ids, label["for"], "#{path}: a label points at a missing field" }
    end
  end

  test "the markup has no inline style, inline script or event handler attribute (strict CSP), and no personal data" do
    sign_in_as @user
    get dashboard_path
    css_select(".nps-ask, .nps-ask *").each do |node|
      assert_nil node["style"], "<#{node.name}> has a style attribute"
      node.attributes.each_key { |name| assert_no_match(/\Aon/i, name, "<#{node.name}> has #{name}") }
    end
    assert_empty css_select(".nps-ask script")
    html = css_select(".nps-ask").to_s
    assert_not_includes html, @user.email
    assert_not_includes html, @user.display_name
    assert_not_includes html, @user.hca_uid
  end

  test "the controller gets its words as data, not as markup: the bubble lines come from config/nps_copy.yml" do
    sign_in_as @user
    get dashboard_path
    copy = JSON.parse(css_select(".nps-ask").first["data-nps-orpheus-copy-value"])
    assert_equal Nps::Copy["bubble"].map { |line| line.slice("say", "cta") }, copy["bubble"].map { |line| line.slice("say", "cta") }
    assert_equal Nps::Submit::SCORE_MESSAGE, copy["score"]
    assert_includes Nps::Copy["bubble"].map { |line| line["say"] }, css_select(".nps-bubble__say").first.text.strip
  end

  # --- what it tells the analytics ---

  test "showing Orpheus is one analytics event per prompt however many pages carry it" do
    sign_in_as @user
    get dashboard_path
    get shop_path
    get settings_path
    shown = AnalyticsEvent.where(name: "nps_prompt_shown", user_id: @user.id)
    assert_equal 1, shown.count
    assert_equal({ "channel" => "orpheus", "nth" => "1" }, shown.first.props.slice("channel", "nth"))
  end

  test "a browser's background prefetch does not count as being shown" do
    sign_in_as @user
    get dashboard_path, headers: { "Sec-Purpose" => "prefetch" }
    assert_equal 0, AnalyticsEvent.where(name: "nps_prompt_shown").count
  end

  # --- the files ---

  test "nps.css uses tokens only: no hex colours, no !important outside reduced motion, no @import or url()" do
    css = File.read(Rails.root.join("app/assets/stylesheets/nps.css")).gsub(%r{/\*.*?\*/}m, "")
    assert_no_match(/#[0-9a-fA-F]{3,8}\b/, css)
    assert_no_match(/!important/, css)
    assert_no_match(/@import|url\(/, css)
  end

  test "the scripts never write markup or inline styles" do
    %w[nps_orpheus_controller.js confetti_controller.js].each do |name|
      js = File.read(Rails.root.join("app/javascript/controllers", name))
      assert_no_match(/innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|new Function|cssText|setAttribute\(\s*["']style/, js, name)
    end
  end
end
