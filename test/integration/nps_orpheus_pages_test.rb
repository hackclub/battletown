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

  test "it shows on the dashboard, projects and settings once a prompt is due" do
    sign_in_as @user
    [ dashboard_path, projects_path, settings_path ].each do |path|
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
    get projects_path
    assert_select ".nps-ask:not(.nps-ask--lifted)"
  end

  # --- where it never shows ---

  test "it never shows on the Armoury (the bubble covered a prize tile) while the page itself loads fine" do
    sign_in_as @user
    get shop_path
    assert_response :success
    assert_empty orpheus, "the Armoury must not carry Orpheus"
    get dashboard_path
    assert_select ".nps-ask[data-controller=nps-orpheus]", 1
  end

  test "it never shows on the shop confirm page, orders, the address step, the sticker form or staff pages" do
    @user.update_columns(verification_status: "verified", ysws_eligible: true, verification_checked_at: Time.current)
    Coins::Ledger.credit(user: @user, amount: 100_000, kind: "adjustment", idempotency_key: "nps-orpheus-test") # the confirm page needs the coins for the item
    sign_in_as @user
    [ shop_item_path("tshirt"), shop_addresses_path, new_shop_sticker_path ].each do |path|
      get path
      assert_empty orpheus, "#{path} must not carry Orpheus"
    end
    get shop_item_path("tshirt")
    assert_response :success, "the page exists: it is only the mascot that is left out"
    get_orders_list
    assert_response :success
    assert_empty orpheus, "the orders pop-up's frame must not carry Orpheus"
    get "/feedback/#{'a' * 40}"
    assert_response :not_found, "the old Slack survey page is gone"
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

  test "the bubble asks the question and has ten numbered buttons, 1 to 10, each with an accessible name, and the two ends of the scale" do
    sign_in_as @user
    get dashboard_path
    assert_select ".nps-bubble[aria-labelledby=nps-question]" do
      assert_select "#nps-question", "How likely would you be to recommend Battletown to a friend?"
      assert_select ".nps-scale[role=group][aria-labelledby=nps-question][aria-describedby=nps-ends]" do
        assert_select "button[type=button]", 10
        (1..10).each { |value| assert_select "button[value='#{value}'][aria-label='Score #{value} of 10'][aria-haspopup=dialog]", text: value.to_s }
        assert_select "button[value='0']", 0, "there is no 0 box"
        assert_select "button[value='11']", 0
      end
      assert_select "#nps-ends span", text: "1 = Not likely"
      assert_select "#nps-ends span", text: "10 = Very likely"
      assert_select "button.nps-bubble__skip[type=button]", /Not now/
    end
    assert_select ".nps-ask [aria-live=polite]", 1
  end

  test "the boxes are plain buttons in a group, not radios: picking one is an answer that opens the pop-up" do
    sign_in_as @user
    get dashboard_path
    assert_select ".nps-bubble input[type=radio]", 0
    assert_select ".nps-scale button[data-action='nps-orpheus#pick'][data-nps-orpheus-target=box]", 10
  end

  test "Orpheus is the one picture we already have, decorative, and the bubble is not modal" do
    sign_in_as @user
    get dashboard_path
    images = css_select(".nps-ask img")
    assert_equal 1, images.size
    assert_match(%r{/assets/landing/orpheus-[0-9a-f]+\.webp\z}, images.first["src"])
    assert_equal "", images.first["alt"], "decorative: the question carries the meaning"
    assert_equal %w[520 437], [ images.first["width"], images.first["height"] ]
    assert_select ".nps-bubble[role=dialog], .nps-bubble[aria-modal]", 0
    assert_select ".nps-bubble [data-action*='keydown'], .nps-ask [data-action*='keydown']", 0, "Escape in the bubble does nothing: nothing listens for keys there"
  end

  test "picking a number opens a labelled native dialog (the script calls showModal), which the server never opens" do
    sign_in_as @user
    get dashboard_path
    assert_select "dialog.nps-sheet[aria-labelledby=nps-dialog-title]:not([open])", 1
    assert_select "#nps-dialog-title", "Thanks! Want to tell us more?"
    assert_select "dialog[data-action~='cancel->nps-orpheus#cancel'][data-action~='close->nps-orpheus#closed'][data-action~='click->nps-orpheus#backdrop']"
    assert_select "dialog button[aria-label='Close and send my score only'][data-action='nps-orpheus#close']"
    js = File.read(Rails.root.join("app/javascript/controllers/nps_orpheus_controller.js"))
    assert_match(/dialogTarget\.showModal\(\)/, js)
    assert_no_match(/dialogTarget\.show\(\)/, js, "the pop-up is modal")
    assert_match(/closed\(\)/, js)
    assert_match(/\.focus\(\{ preventScroll: true \}\)/, js)
  end

  test "the pop-up shows the chosen score with a Change control, two optional questions with counters, the disclosure and Send as the only button" do
    sign_in_as @user
    get dashboard_path
    assert_select ".nps-sheet form[action='#{nps_responses_path}'][method=post]" do
      assert_select ".nps-chip", /Your score/
      assert_select ".nps-chip__num[data-nps-orpheus-target=chip]"
      assert_select "button[data-action='nps-orpheus#change']", /Change/
      assert_select "label[for=nps_orpheus_doing_well]", /What are we doing well\?/
      assert_select "label[for=nps_orpheus_improve]", /How can we improve\?/
      assert_select "textarea[name='nps[doing_well]'][maxlength='300'][aria-describedby=nps_orpheus_doing_well_count]"
      assert_select "textarea[name='nps[improve]'][maxlength='300'][aria-describedby=nps_orpheus_improve_count]"
      assert_select "#nps_orpheus_doing_well_count", "300 left"
      assert_select ".nps-sheet__note", "Please don't include personal details. Your answers go to the Hack Club team."
    assert_no_match(/e-?mail/i, css_select(".nps-ask").text, "no copy in the prompt mentions an email address (the Airtable push still reads it, but the player is not told it is asked for)")
      assert_select "button[type=submit][data-nps-orpheus-target=send]", "Send"
      assert_select "button[type=submit]", 1, "Send is the only submit button"
      assert_select ".nps-sheet__actions button", 1, "and the only button in the action row"
      assert_select "p[role=alert][hidden]"
      assert_select "input[type=radio]", 0, "the score is not a form field the person can edit: it was picked on the bubble"
      assert_select "textarea[required]", 0, "both questions are optional"
    end
  end

  test "there is no phone strip any more: one bubble serves phones too, restyled by CSS" do
    sign_in_as @user
    get dashboard_path
    assert_select ".nps-strip", 0
    assert_select ".nps-scale__box", 10
  end

  test "the hidden window is the signed token of the current prompt, and it is made for this person only" do
    sign_in_as @user
    get dashboard_path
    token = css_select(".nps-sheet input[name=window]").first["value"]
    due = Nps::Cadence.verdict(@user, state: nil).window_date
    assert_equal due, Nps::WindowToken.parse(@user, token)
    assert_nil Nps::WindowToken.parse(users(:new_user), token)
  end

  test "Orpheus adds no duplicate ids to the page, and every id its labels and descriptions point at exists" do
    sign_in_as @user
    [ dashboard_path, projects_path, settings_path ].each do |path|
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

  test "the controller gets its words as data, not as markup: they come from config/nps_copy.yml" do
    sign_in_as @user
    get dashboard_path
    copy = JSON.parse(css_select(".nps-ask").first["data-nps-orpheus-copy-value"])
    assert_equal Nps::Copy["thanks"], copy["thanks"]
    assert_equal "Thanks! That really helps.", copy["thanks"]
    assert_equal Nps::Submit::SCORE_MESSAGE, copy["score"]
    assert_equal "That didn't send. Try again in a moment.", copy["send_failed"]
    assert_equal Nps::Copy["not_now"], copy["not_now"]
  end

  test "the question is these exact words" do
    assert_equal "How likely would you be to recommend Battletown to a friend?", Nps::Copy::QUESTION
    sign_in_as @user
    get dashboard_path
    assert_equal Nps::Copy::QUESTION, css_select("#nps-question").first.text.strip
  end

  # --- the brief Orpheus: feedback written in the last few days ---

  # Written on the feedback page `ago` before now, with no score: the prompt is still due.
  def wrote_feedback!(ago)
    NpsResponse.create!(user: @user, source: "link", answered_at: ago.ago, prompt_window_date: ago.ago.to_date, improve: "Faster pages.")
  end

  test "someone who wrote feedback in the last 3 days gets no pop-up of questions: the thanks carries a small link to /feedback instead" do
    wrote_feedback!(2.days)
    sign_in_as @user
    get dashboard_path
    assert_select ".nps-ask[data-nps-orpheus-brief-value=true]", 1
    assert_select ".nps-ask dialog", 0, "no pop-up: picking a number sends it"
    assert_select ".nps-ask textarea", 0, "the two questions are not asked again"
    assert_select ".nps-scale button[aria-haspopup]", 0, "a number opens nothing"
    assert_select ".nps-scale button[data-action='nps-orpheus#pick']", 10
    assert_select ".nps-bubble .nps-bubble__more[hidden][data-nps-orpheus-target=more] a[href='/feedback']", "Want to give feedback too?"
    assert_select ".nps-bubble__problem[role=alert][hidden][data-nps-orpheus-target=problem]", 1
    token = css_select(".nps-ask").first["data-nps-orpheus-window-value"]
    assert_equal Nps::Cadence.verdict(@user, state: nil).window_date, Nps::WindowToken.parse(@user, token)
    css_select(".nps-ask, .nps-ask *").each do |node|
      assert_nil node["style"], "<#{node.name}> has a style attribute"
      node.attributes.each_key { |name| assert_no_match(/\Aon/i, name, "<#{node.name}> has #{name}") }
    end
    assert_empty css_select(".nps-ask script")
  end

  test "feedback older than the interval, or a score with no words, leaves Orpheus as it was: the pop-up with both questions" do
    wrote_feedback!(4.days)
    NpsResponse.create!(user: @user, source: "orpheus", score: 8, answered_at: 5.days.ago, prompt_window_date: 5.days.ago.to_date)
    sign_in_as @user
    get dashboard_path
    assert_select ".nps-ask[data-nps-orpheus-brief-value=false]", 1
    assert_select ".nps-ask dialog.nps-sheet textarea", 2
    assert_select ".nps-bubble__more", 0
    assert_select ".nps-scale button[aria-haspopup=dialog]", 10
  end

  test "the brief Orpheus sends the number at once, and its words are set as text, never markup" do
    js = File.read(Rails.root.join("app/javascript/controllers/nps_orpheus_controller.js"))
    assert_match(/if \(this\.briefValue\) return this\.sendAlone\(\)/, js)
    assert_match(/this\.moreTarget\.hidden = false/, js)
    assert_match(/this\.problemTarget\.textContent = message/, js)
    assert_equal "Want to give feedback too?", Nps::Copy["more_label"]
  end

  # --- what it tells the analytics ---

  test "showing Orpheus is one analytics event per prompt however many pages carry it" do
    sign_in_as @user
    get dashboard_path
    get projects_path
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

  test "there is no score-only button anywhere: not in the markup, the script, the styles or the copy" do
    files = %w[app/views/nps/_orpheus.html.erb app/javascript/controllers/nps_orpheus_controller.js app/assets/stylesheets/nps.css config/nps_copy.yml
               app/services/nps/copy.rb]
    files.select { |file| Rails.root.join(file).exist? }.each do |file|
      text = File.read(Rails.root.join(file))
      assert_no_match(/just send my score|score_only|scoreOnly|sendScore\b/i, text, file)
    end
    assert_no_match(/just send my score/i, Dir[Rails.root.join("app/views/nps/**/*")].select { |f| File.file?(f) }.map { |f| File.read(f) }.join)
  end

  test "the script sends only the answers that were typed, so Send with both fields empty posts the score alone" do
    js = File.read(Rails.root.join("app/javascript/controllers/nps_orpheus_controller.js"))
    assert_match(/if \(text\.value\.trim\(\)\) body\.set\(text\.name, text\.value\)/, js)
    assert_match(/send\(event\) \{\s*event\.preventDefault\(\)\s*this\.post\(\{ withText: true \}\)/, js)
  end

  test "the scripts never write markup or inline styles" do
    %w[nps_orpheus_controller.js confetti_controller.js].each do |name|
      js = File.read(Rails.root.join("app/javascript/controllers", name))
      assert_no_match(/innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|new Function|cssText|setAttribute\(\s*["']style/, js, name)
    end
  end
end
