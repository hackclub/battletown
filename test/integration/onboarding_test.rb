require "test_helper"
require_relative "../support/hackatime_helper"

class OnboardingTest < ActionDispatch::IntegrationTest
  include HackatimeHelper
  PRIZE_STEP_FOR_TEST = OnboardingsController::STEPS.index("prize")
  setup do
    OmniAuth.config.test_mode = true
    travel_to Time.utc(2026, 12, 1, 12) # big prizes are hidden as days run out before the program ends; the real clock would change what is offered
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    # Someone at the last step got there through the account step, which needs a Hackatime connection.
    if user.persisted? && user.onboarding_step >= 6 && !user.onboarded? && user.hackatime_connection.nil?
      connect_hackatime(user, uid: (9000 + user.id).to_s)
    end
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def step(name, params = {})
    walk_quiz_to(name) unless %w[age prize found].include?(name)
    connect_hackatime_for_session_user if name == "account"
    patch onboarding_step_path(name), params: { user: params }
  end

  # Hackatime is required to finish the account step, so a test that gets that far has the signed-in person connect first.
  def connect_hackatime_for_session_user
    user = User.find_by(id: session[:user_id])
    connect_hackatime(user, uid: (9000 + user.id).to_s) if user && !user.onboarded? && user.hackatime_connection.nil?
  end

  # Hackatime works, so the account step passes with no screen and the next one is "How did you find us?".
  def reach_found(user)
    user.update!(prize_key: "tshirt") if user.prize_key.blank? # a missing prize sends them back to pick one
    connect_hackatime(user, uid: (9000 + user.id).to_s) if user.hackatime_connection.nil?
    get onboarding_step_path("account")
    assert_redirected_to onboarding_step_path("found")
  end

  def finish_through(user, last)
    steps = {
      "prize" => { prize_key: "tshirt" },
      "schedule" => { coding_day_names: %w[monday friday], coding_time: "18:30", time_zone: "UTC" },
      "account" => {}
    }
    steps.each { |name, params| step(name, params); break if name == last }
    user.reload
  end

  test "unknown steps are not routable" do
    sign_in_as users(:new_user)
    get "/onboarding/nope"
    assert_response :not_found
  end

  test "index sends users to their furthest unlocked step" do
    sign_in_as users(:new_user)
    get onboarding_path
    assert_redirected_to onboarding_step_path("prize")
    users(:new_user).update!(onboarding_step: 3)
    get onboarding_path
    assert_redirected_to onboarding_step_path("schedule")
  end

  test "full happy path completes onboarding" do
    user = users(:new_user)
    sign_in_as user

    get onboarding_step_path("prize")
    assert_response :success
    assert_select "progress.onboarding-top__bar[value='1']" # a signed-in person skips the age screen

    step("prize", prize_key: "tshirt")
    assert_redirected_to onboarding_step_path("motivation")
    follow_redirect!
    assert_select ".transition--proof", 0 # no others-like-you splash
    assert_select "#onboarding-prize-dock", (Prize.find("tshirt").image.present? ? 1 : 0) # the docked picture, only for a prize that has one

    step("schedule", coding_day_names: %w[monday wednesday], coding_time: "18:30", time_zone: "UTC")
    assert_redirected_to onboarding_step_path("account") # signed in there is no sign-up screen

    step("account") # Hackatime connects on the way; the account step only sends them back to itself
    assert_redirected_to onboarding_step_path("account")
    reach_found(user)
    step("found", heard_about: "A friend")
    assert_redirected_to onboarding_step_path("celebrate")

    user.reload
    assert_equal "tshirt", user.prize_key
    assert_equal 5, user.coding_days
    assert_equal "A friend", user.heard_about
    assert_equal 6, user.onboarding_step
    assert_not user.onboarded?
    assert_empty user.projects # onboarding never makes a project

    get onboarding_step_path("celebrate")
    assert_response :success
    step("celebrate")
    assert_redirected_to dashboard_path
    assert user.reload.onboarded?
  end

  test "bad values are rejected and nothing advances" do
    user = users(:new_user)
    sign_in_as user

    step("prize", prize_key: "nope")
    assert_response :unprocessable_content
    step("prize")
    assert_response :unprocessable_content
    assert_equal 0, user.reload.onboarding_step
    assert_nil user.prize_key

    finish_through(user, "prize")
    step("schedule", coding_day_names: %w[monday], coding_time: "25:99", time_zone: "UTC")
    assert_response :unprocessable_content
    step("schedule", coding_day_names: %w[monday], coding_time: "18:00", time_zone: "not a zone")
    assert_response :unprocessable_content
    step("schedule", coding_day_names: %w[funday], coding_time: "18:00", time_zone: "UTC")
    assert_response :unprocessable_content
    assert_equal 3, user.reload.onboarding_step
  end

  test "cannot skip ahead" do
    user = users(:new_user)
    sign_in_as user

    get onboarding_step_path("schedule")
    assert_redirected_to onboarding_step_path("prize")
    step("celebrate")
    assert_redirected_to onboarding_step_path("prize")
    assert_not user.reload.onboarded?
    step("account", referral_source: "haven")
    assert_redirected_to onboarding_step_path("prize")
    assert_nil user.reload.referral_source
  end

  test "the found step is skipped when the person already has a referral source, and the source is never overwritten" do
    user = users(:new_user)
    user.update!(referral_source: "haven", onboarding_step: 5, prize_key: "tshirt")
    sign_in_as user
    reach_found(user)
    get onboarding_step_path("found")
    assert_redirected_to onboarding_step_path("celebrate") # nothing to ask: a referral link already told us
    step("found", heard_about: "A friend")
    assert_equal "haven", user.reload.referral_source
  end

  test "the found step is also skipped when they already said how they found us" do
    user = users(:new_user)
    user.update!(heard_about: "A video", onboarding_step: 5, prize_key: "tshirt")
    sign_in_as user
    reach_found(user)
    get onboarding_step_path("found")
    assert_redirected_to onboarding_step_path("celebrate")
  end

  test "the found step asks, in their own words, how they found Battletown, and Continue needs an answer" do
    user = users(:new_user)
    user.update!(onboarding_step: 5)
    sign_in_as user
    reach_found(user)

    get onboarding_step_path("found")
    assert_response :success
    assert_select "h1", "How did you find Battletown?"
    assert_select "fieldset input[type=radio][name='user[heard_about]']", OnboardingsHelper::HEARD_ABOUT_CHIPS.size
    assert_select "input#user_heard_about_other_text[type=text][maxlength='#{User::HEARD_ABOUT_MAX}']"
    assert_select "select#user_referral_source", 0

    step("found", heard_about: "   ")
    assert_response :unprocessable_content
    assert_select ".error-summary", /Tell us how you found Battletown/
    assert_nil user.reload.heard_about

    step("found", heard_about: "x" * (User::HEARD_ABOUT_MAX + 1))
    assert_response :unprocessable_content
    assert_nil user.reload.heard_about
  end
  test "the answer is saved with its spaces squeezed, and moves on to the last step" do
    user = users(:new_user)
    user.update!(onboarding_step: 5)
    sign_in_as user
    reach_found(user)
    step("found", heard_about: "  A friend   showed me\nHack Club ")
    assert_redirected_to onboarding_step_path("celebrate")
    assert_equal "A friend showed me Hack Club", user.reload.heard_about
  end
  test "completion is idempotent" do
    user = users(:new_user)
    user.update!(onboarding_step: 6)
    sign_in_as user

    step("celebrate")
    first = user.reload.onboarded_at
    assert first
    step("celebrate")
    assert_redirected_to dashboard_path
    assert_equal first, user.reload.onboarded_at
  end

  test "the zone chosen while onboarding sets the sign-up date, and re-saving the schedule later never moves it" do
    user = users(:new_user) # created at midnight UTC on 1 January: still 31 December in International Date Line West
    sign_in_as user
    finish_through(user, "prize")
    step("schedule", coding_day_names: %w[monday], coding_time: "18:30", time_zone: "International Date Line West")
    assert_equal Date.new(2025, 12, 31), Hours::Days.first_counted_date(user.reload)

    step("account")
    reach_found(user)
    step("found", heard_about: "A friend")
    step("celebrate")
    assert user.reload.onboarded?
    step("schedule", coding_day_names: %w[monday], coding_time: "18:30", time_zone: "UTC")
    assert_equal "UTC", user.reload.time_zone
    assert_equal Date.new(2025, 12, 31), Hours::Days.first_counted_date(user)
  end

  test "finished onboarding is closed: every page, Back included, goes to the dashboard, and nothing is saved" do
    user = users(:onboarded)
    sign_in_as user
    before = user.prize_key

    get onboarding_path
    assert_redirected_to dashboard_path
    %w[age prize schedule signup account found celebrate].each do |name|
      get onboarding_step_path(name)
      assert_redirected_to dashboard_path, "#{name} should be closed"
      assert_equal "no-store", response.headers["Cache-Control"]
    end
    patch onboarding_step_path("prize"), params: { user: { prize_key: "sticker_pack" } }
    assert_redirected_to dashboard_path
    assert_equal before, user.reload.prize_key
  end

  test "no prize is preselected for a new user" do
    sign_in_as users(:new_user)
    get onboarding_step_path("prize")
    assert_select "input[type=radio][checked]", 0
  end

  test "user ids in params are ignored" do
    user = users(:new_user)
    sign_in_as user
    patch onboarding_step_path("prize"), params: { user: { prize_key: "tshirt", id: users(:onboarded).id, onboarded_at: Time.current } }
    assert_not user.reload.onboarded?
    assert_equal "tshirt", user.prize_key
    assert_equal "tshirt", users(:onboarded).reload.prize_key
  end

  test "a scalar or malformed user param is rejected cleanly instead of raising" do
    user = users(:new_user)
    sign_in_as user
    patch onboarding_step_path("prize"), params: { user: "abc" }
    assert_response :unprocessable_content
    patch onboarding_step_path("prize"), params: { user: [ "abc" ] }
    assert_response :unprocessable_content
    assert_nil user.reload.prize_key
  end

  test "the celebration has confetti and no sound toggle" do
    sign_in_as users(:new_user)
    users(:new_user).update!(onboarding_step: 6)
    connect_hackatime(users(:new_user))
    get onboarding_step_path("celebrate")
    assert_response :success

    assert_select "[data-controller=onboarding-celebration]" do
      assert_select "[data-onboarding-celebration-target=confetti]"
      assert_select "[data-onboarding-celebration-target=sound]", 0
      assert_select "button[aria-pressed]", 0
    end
  end

  test "the celebration loads no external media and the importmap stays same-origin" do
    sign_in_as users(:new_user)
    users(:new_user).update!(onboarding_step: 6)
    connect_hackatime(users(:new_user))
    get onboarding_step_path("celebrate")

    assert_select "audio, video, source, embed, object, iframe", 0
    css_select("script[src]").each { |script| assert_no_match %r{\A(https?:)?//}, script["src"] }

    importmap = JSON.parse(css_select("script[type=importmap]").first.text)
    assert_includes importmap["imports"], "controllers/onboarding_celebration_controller"
    importmap["imports"].each_value { |path| assert path.start_with?("/"), "#{path} is not same-origin" }
  end

  # -- restyle: progress semantics, labels, error summaries --------------------------------------------

  test "every step shows the quick-progress label and a native progress bar" do
    user = users(:new_user)
    user.update!(onboarding_step: 6)
    sign_in_as user

    %w[prize schedule found].each do |name|
      walk_quiz_to(name)
      get onboarding_step_path(name)
      assert_response :success
      assert_select ".onboarding-top #onboarding-progress-label", OnboardingsHelper::STEP_COPY.fetch(name)[:progress]
      assert_select ".onboarding-top progress.onboarding-top__bar[max][value][aria-labelledby='onboarding-progress-label']"
      assert_select "h1", 1
      step(name, { "prize" => { prize_key: "tshirt" }, "schedule" => { coding_day_names: %w[monday], coding_time: "18:30", time_zone: "UTC", pace_minutes: 60 } }.fetch(name, {})) if name != "found"
    end
  end

  test "the prize cards show the time needed and each radio sits directly before its card body" do
    sign_in_as users(:new_user)
    get onboarding_step_path("prize")

    assert_select "fieldset legend", "Prize"
    assert_select "label.choice", Prize.paid.size
    Prize.paid.each do |prize|
      assert_select "label.choice:has(input.choice__input[type=radio][name='user[prize_key]'][value='#{prize.key}'])", /#{Regexp.escape(prize.hours_text)}|a day/ # hours a day (against the stand-in), the total hours when that is over 8 a day
    end
  end

  test "the form fields have visible labels" do
    user = users(:new_user)
    user.update!(onboarding_step: 3)
    sign_in_as user

    get onboarding_step_path("schedule")
    assert_select "legend", "Daily pace"
    assert_select ".choice-grid--rows input[type=radio][name='user[pace_minutes]']", 6

    user.update!(onboarding_step: 5)
    reach_found(user)
    get onboarding_step_path("found")
    assert_select "fieldset legend", /How did you find Battletown/
  end

  test "an invalid step shows a summary that links to the field, and marks the field invalid" do
    user = users(:new_user)
    user.update!(onboarding_step: 6, onboarded_at: Time.current) # editing; the zone is sent by the browser, with no picker
    sign_in_as user

    step("schedule", coding_day_names: %w[monday], coding_time: "18:00", time_zone: "not a zone")
    assert_response :unprocessable_content
    assert_select ".error-summary[role=alert][tabindex='-1'][data-onboarding-step-target=errors]" do
      assert_select "a[href='#user_time_zone']", /Choose your time zone from the list/
    end

    step("schedule", coding_time: "18:00", time_zone: "UTC")
    assert_select ".error-summary", /Pick at least one day/ # the first-run form always sends days; the server still refuses none
  end

  test "every single-choice step is native radios that send on their own: no Continue, and the server still validates" do
    user = users(:new_user)
    sign_in_as user
    step("prize")
    assert_response :unprocessable_content # the server still refuses an empty prize
    assert_select "form .choice-grid--cards input[type=radio][name='user[prize_key]']", Prize.paid.count
    assert_select "form:not(.onboarding-top__signin-form) button.btn", 0
    assert_select "p#onboarding-lead"

    finish_through(user, "prize")
    walk_quiz_to("schedule")
    get onboarding_step_path("schedule")
    assert_select "form input[type=range]", 1 # the pace is the one accepted exception: a six-stop slider with its own Continue
    assert_select "form .slider__stop", 6
  end

  test "a missing prize is reported against the first option" do
    user = users(:new_user)
    sign_in_as user
    step("prize")
    assert_select ".error-summary a[href='#user_prize_key_#{Prize.paid.first.key}']", "Pick a prize to continue"
    assert_select "#user_prize_key_#{Prize.paid.first.key}"
  end

  test "radios stay directly beside their card after a failed submit" do
    sign_in_as users(:new_user)
    step("prize")
    assert_select ".field_with_errors", 0
    assert_select "label.choice input.choice__input", Prize.paid.size
  end

  test "the account step asks for Hackatime, and passes by itself once it works" do
    user = users(:new_user)
    user.update!(onboarding_step: 5)
    sign_in_as user

    get onboarding_step_path("account")
    assert_response :success
    assert_select "form[action='/auth/hackatime'] button", /Continue to Hackatime/
    assert_select "select#user_referral_source", 0 # no referral field here: it has its own step

    patch onboarding_step_path("account"), params: { user: { referral_source: "terra" } }
    assert_redirected_to onboarding_step_path("account")
    assert_nil user.reload.referral_source

    connect_hackatime(user)
    get onboarding_step_path("account")
    assert_redirected_to onboarding_step_path("found")
    assert_equal 5, user.reload.onboarding_step
  end

  test "the schedule step says nothing about Slack: that card lives on the dashboard" do
    user = users(:new_user)
    user.update!(onboarding_step: 3, slack_id: nil)
    sign_in_as user
    get onboarding_step_path("schedule")
    assert_select "[role=note]", 0
    assert_no_match(/Slack/, response.body)
  end

  test "the last step keeps the controls and no longer holds the pledge" do
    user = users(:new_user)
    user.update!(onboarding_step: 6, prize_key: "tshirt", coding_days: 127, coding_time: "18:30", time_zone: "UTC")
    sign_in_as user
    get onboarding_step_path("celebrate")

    assert_select ".pledge__text", 0
    assert_select "#onboarding-prize-dock", 0
    assert_select "button.celebration__sound", 0
    assert_select "form[action='#{onboarding_step_path("celebrate")}'] button", "Enter Battletown"
  end

  test "coming back from sign-in goes straight to the Hackatime setup" do
    user = users(:new_user)
    user.update!(onboarding_step: 4, prize_key: "tshirt", project_kind: "game", coding_days: 127, coding_time: "18:30", pace_minutes: 120, time_zone: "UTC")
    sign_in_as user
    get onboarding_path
    follow_redirect!
    assert_select ".pledge__text", 0
    assert_select "h1", "Step 2 of 2: Hackatime"
  end

  # -- before sign-in: age gate, session draft, sign-up, social proof ------------------------------------

  def anonymous_through(last)
    steps = [
      [ "age", { age_group: "teen" } ],
      [ "prize", { prize_key: "tshirt" } ],
      [ "schedule", { coding_day_names: %w[monday friday], coding_time: "18:30", time_zone: "UTC" } ]
    ]
    steps.each { |name, params| step(name, params); break if name == last }
  end

  test "visitors start onboarding without an account, at the age question" do
    get onboarding_path
    assert_redirected_to onboarding_step_path("age")
    follow_redirect!
    assert_response :success
    assert_select "h1", "How old are you?"
    assert_select ".choice-grid--rows label.choice:has(input[name='user[age_group]'][value=teen])", /teen aged 13–18/
    assert_select ".choice-grid--rows label.choice:has(input[name='user[age_group]'][value=adult])", /not 13–18/
    assert_select "button", text: /Continue/, count: 0 # a pick answers and moves on
  end

  test "onboarding has no site header, no Dev login button and no footer: the strip is the top, with a plain Sign in for visitors" do
    get onboarding_step_path("age")
    assert_select ".site-header", 0
    assert_select "form[action='/dev_login']", 0
    assert_select ".site-footer", 0
    assert_select ".onboarding-page .onboarding-top" do
      assert_select "a.onboarding-top__logo[href='#{root_path}'] img[src*='logo']"
      assert_select ".onboarding-top__side form[action='/auth/hack_club'] button.btn[data-variant=strip].onboarding-top__signin", "Sign in"
    end
  end

  test "a signed-in person in the flow sees the strip with no Sign in and no site header" do
    sign_in_as users(:new_user)
    get onboarding_step_path("prize")
    assert_select ".site-header", 0
    assert_select ".site-footer", 0
    assert_select ".onboarding-top a.onboarding-top__logo"
    assert_select ".onboarding-top form[action='/auth/hack_club']", 0
  end

  test "the sign-up step links once to Hack Club's global terms and privacy policy, since there is no footer to do it" do
    anonymous_through("schedule")
    walk_quiz_to("signup")
    get onboarding_step_path("signup")
    assert_select ".onboarding__panel a", text: "Hack Club's terms and privacy policy", count: 1
    assert_select ".onboarding__panel a[href='https://hackclub.com/privacy-and-terms/'][rel='noopener noreferrer']", 1
    assert_select ".onboarding__panel a[href='https://hackclub.com/privacy-and-terms/'][target]", 0
    assert_select ".onboarding__panel a[href='/privacy'], .onboarding__panel a[href='/terms']", 0
    assert_select ".pledge__terms", text: "By signing up you agree to Hack Club's terms and privacy policy."
  end

  test "the progress bar sits at the top, its numbers are for screen readers only, and there is no back button" do
    get onboarding_step_path("age")
    assert_select ".onboarding-top progress.onboarding-top__bar[max][value='1']"
    assert_select ".onboarding-top .visually-hidden #onboarding-progress-step", /\AStep 1 of \d+\z/
    assert_select ".onboarding-top__back", 0
    assert_select ".onboarding-top__head", 0

    anonymous_through("age")
    get onboarding_step_path("prize")
    assert_select "progress.onboarding-top__bar[value='2']"
    assert_select ".onboarding-top__back", 0
  end

  test "the welcome splash plays once per visit and is left out when signed in" do
    get onboarding_step_path("age")
    assert_select ".transition--welcome[data-turbo-temporary]", /Welcome to/
    assert_select ".transition--welcome img.transition__logo"
    get onboarding_step_path("age")
    assert_select ".transition", 0

    reset!
    sign_in_as users(:new_user)
    get onboarding_step_path("prize")
    assert_select ".transition", 0
  end

  test "someone who is not a teen is told kindly and cannot continue" do
    step("age", age_group: "adult")
    assert_response :unprocessable_content # Turbo only shows form responses that redirect or carry an error status
    assert_select "h1", /just for teens/
    get onboarding_step_path("prize")
    assert_redirected_to onboarding_step_path("age")
    step("age", age_group: "nonsense")
    assert_select "h1", /just for teens/
    patch onboarding_step_path("age"), params: { user: "abc" }
    assert_response :unprocessable_content
    patch onboarding_step_path("age")
    assert_response :unprocessable_content
  end

  test "the Slack-not-linked note is only for signed-in users, never for visitors who have no account yet" do
    anonymous_through("prize")
    walk_quiz_to("schedule")
    get onboarding_step_path("schedule")
    assert_response :success
    assert_select "[role=note]", 0
  end

  test "signing in does not erase the schedule an unfinished account already has" do
    user = User.create!(hca_uid: "ident!returning", coding_days: 31, coding_time: "07:15", time_zone: "UTC", onboarding_step: 3)
    anonymous_through("prize")
    sign_in_as user
    user.reload
    assert_equal [ 31, "07:15", "UTC", "tshirt" ], [ user.coding_days, user.coding_time, user.time_zone, user.prize_key ]
  end

  test "a prize archived between picking it and signing in does not break the sign-in" do
    anonymous_through("schedule")
    ShopItem.find_by!(key: "tshirt").update!(active: false)
    Prize.reload!
    assert_nothing_raised { sign_in_as User.new(hca_uid: "ident!late") }
    user = User.find_by!(hca_uid: "ident!late")
    assert_nil user.prize_key
    assert_equal [ "18:30", PRIZE_STEP_FOR_TEST ], [ user.coding_time, user.onboarding_step ] # the rest is kept
    follow_redirect!
    assert_redirected_to onboarding_step_path("prize") # and they pick another prize, whatever the quiz had reached
  ensure
    ShopItem.find_by(key: "tshirt")&.update!(active: true)
    Prize.reload!
  end

  test "visitors cannot skip ahead or reach the signed-in steps" do
    get onboarding_step_path("schedule")
    assert_redirected_to onboarding_step_path("age")
    anonymous_through("schedule")
    %w[account found celebrate].each do |name|
      get onboarding_step_path(name)
      assert_redirected_to onboarding_step_path("signup")
    end
    patch onboarding_step_path("celebrate")
    assert_redirected_to onboarding_step_path("signup")
  end

  test "bad answers are rejected before sign-in too" do
    step("age", age_group: "teen")
    step("prize", prize_key: "nope")
    assert_response :unprocessable_content
    step("prize", prize_key: "tshirt")
    walk_quiz_to("schedule")
    get onboarding_step_path("schedule")
    assert_response :success
  end

  test "answers live in the session until sign-in: no user is created, the sign-up step summarises them" do
    assert_no_difference [ "User.count", "Project.count" ] do
      anonymous_through("schedule")
    end
    walk_quiz_to("signup")
    get onboarding_step_path("signup")
    assert_response :success
    assert_select "form[action='/auth/hack_club'][method=post][data-turbo=false] button", /\ASign up with Hack Club\z/
    assert_select ".pledge__fine", /By signing up you agree to/
    assert_select ".pledge__text", /8BitDo Pro 2/
  end

  test "signing in at the end carries the answers onto the new account, makes no project and goes to the account step" do
    get "/haven"
    anonymous_through("schedule")
    walk_quiz_to("signup")
    sign_in_as User.new(hca_uid: "ident!fresh")
    follow_redirect!
    assert_redirected_to onboarding_step_path("account")

    user = User.find_by!(hca_uid: "ident!fresh")
    assert_equal "tshirt", user.prize_key
    assert_equal 17, user.coding_days
    assert_equal "18:30", user.coding_time
    assert_equal "UTC", user.time_zone
    assert_equal "haven", user.referral_source
    assert_equal 5, user.onboarding_step
    assert_not user.onboarded?
    assert_empty user.projects

    step("account") # connects Hackatime, then passes by itself
    get onboarding_step_path("account")
    assert_redirected_to onboarding_step_path("found")
    get onboarding_step_path("found")
    assert_redirected_to onboarding_step_path("celebrate") # the referral link already told us
    step("celebrate")
    assert_redirected_to dashboard_path
    assert user.reload.onboarded?
  end

  test "someone with an account who signs in mid-onboarding goes to the dashboard and the draft changes nothing" do
    step("age", age_group: "teen")
    step("prize", prize_key: "sticker_pack") # the fixture's own account has tshirt and game
    onboarded = users(:onboarded)
    before = onboarded.attributes.slice("prize_key", "coding_days", "coding_time", "onboarding_step", "onboarded_at")
    assert_no_difference "Project.count" do
      OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: onboarded.hca_uid, extra: { raw_info: {} })
      post "/auth/hack_club"
      follow_redirect!
    end
    assert_redirected_to dashboard_path
    assert_equal before, onboarded.reload.attributes.slice(*before.keys)
    assert_equal "tshirt", onboarded.prize_key
  end

  test "signing in with nothing answered starts a new account at the prize step" do
    sign_in_as User.new(hca_uid: "ident!newcomer")
    follow_redirect!
    assert_redirected_to onboarding_step_path("prize")
    assert_equal 0, User.find_by!(hca_uid: "ident!newcomer").onboarding_step
  end

  test "signing in part-way keeps the answers so far and resumes after them" do
    anonymous_through("prize")
    sign_in_as User.new(hca_uid: "ident!partway")
    assert_equal "tshirt", User.find_by!(hca_uid: "ident!partway").prize_key
    follow_redirect!
    assert_redirected_to onboarding_step_path("motivation")
  end

  test "the motivation answer is kept in the draft and lands on the new account" do
    anonymous_through("prize")
    patch onboarding_step_path("motivation"), params: { answer: { value: "learning" } }
    sign_in_as User.new(hca_uid: "ident!motivated")
    assert_equal "learning", User.find_by!(hca_uid: "ident!motivated").motivation
  end

  test "a signed-in user never sees the age or sign-up steps" do
    sign_in_as users(:new_user)
    get onboarding_step_path("age")
    assert_redirected_to onboarding_step_path("prize")
    users(:new_user).update!(onboarding_step: 4)
    walk_quiz_to("signup")
    get onboarding_step_path("signup")
    assert_redirected_to onboarding_step_path("account")
    get onboarding_step_path("account")
    assert_response :success
  end

  test "the prize step leads straight to the next step with no others-like-you splash" do
    anonymous_through("age")
    step("prize", prize_key: "tshirt")
    assert_redirected_to onboarding_step_path("motivation")
    follow_redirect!
    assert_response :success
    assert_select ".transition--proof", 0
    assert_select "progress.onboarding-top__bar[value='3']"
    assert_select "h1", "What brings you to Battle Town?"
  end


  test "the transition is only for someone still onboarding, never for editing a finished profile, and does not leak to other steps" do
    sign_in_as users(:onboarded)
    step("prize", prize_key: "sticker_pack")
    assert_redirected_to dashboard_path
    get onboarding_step_path("prize")
    assert_select ".transition", 0

    reset!
    anonymous_through("age")
    step("prize", prize_key: "tshirt")
    get onboarding_step_path("prize") # not the step after the one just saved: the flag is dropped, not shown here
    assert_select ".transition", 0
    get onboarding_step_path("schedule")
    assert_select ".transition", 0
  end

  test "the splash and its skip live inside one controller, so the skip actually works; the step is not hidden by its own animation" do
    get onboarding_step_path("age")
    assert_select "section[data-controller~='onboarding-transition'] .transition[data-onboarding-transition-target=overlay][data-action='click->onboarding-transition#skip']"
    assert_select "section[data-action*='turbo:before-cache@document->onboarding-transition#skip']"
    # the entrance animation is on the content, a sibling of the overlay: if it wrapped the overlay, the splash would be invisible
    assert_select ".transition .transition-enter", 0
    assert_select ".onboarding.transition-enter"
  end


  test "a signed-out visitor sent here by a sign-in-to-continue redirect gets a Sign in; the landing page itself has none" do
    get dashboard_path
    assert_redirected_to root_path
    follow_redirect!
    assert_select ".toast[data-category='error'] form[action='/auth/hack_club'] button", "Sign in"
    get root_path
    assert_select "form[action='/auth/hack_club']", 0
  end

  test "the progress strip says in visible text which step you are on, not just with colour" do
    get onboarding_step_path("age")
    assert_select ".onboarding-top #onboarding-progress-step", /\AStep 1 of \d+\z/
    assert_select "progress.onboarding-top__bar[aria-describedby=onboarding-progress-step]"
    anonymous_through("age")
    get onboarding_step_path("prize")
    assert_select "#onboarding-progress-step", /\AStep 2 of \d+\z/
  end

  test "the prize step uses the same cream panel as its siblings, every card has the same structure, and the page carries no extra hint" do
    anonymous_through("age")
    get onboarding_step_path("prize")
    assert_select ".onboarding__panel"
    assert_select ".onboarding__panel--blue", count: 0
    assert_select ".choice-grid--cards .choice", Prize.paid.size
    assert_select ".choice-grid--cards .choice .choice__art ~ .choice__name", Prize.paid.size
    assert_select ".choice__meta", /\Aabout \d+ hours? of coding\z/, Prize.paid.size
    assert_select "p.onboarding__hint", 0 # the page keeps only its heading, one sub-line and the options
  end

  test "the progress label says something different at each step, always starting with 'onboarding progress'" do
    labels = OnboardingsHelper::STEP_COPY.values.map { |copy| copy[:progress] }
    labels.each { |label| assert_match(/\Aonboarding progress/, label) }
    labels.each { |label| assert_no_match(/halfway/, label) } # a label may not claim a place the bar does not show
    get onboarding_step_path("age")
    assert_select "#onboarding-progress-label", "onboarding progress (this will be quick, we promise)"
    anonymous_through("age")
    get onboarding_step_path("prize")
    assert_select "#onboarding-progress-label", "onboarding progress (the fun part: picking a prize)"
  end

  test "an onboarded user editing a step sees it as editing, with the way back being the dashboard, and settings holds the pace slider" do
    sign_in_as users(:onboarded)
    get onboarding_step_path("schedule", edit: 1)
    assert_select "#onboarding-progress-label", "editing your plan"
    assert_select ".onboarding-top__back", 0

    get settings_path
    assert_select "a[href=?]", onboarding_step_path("schedule", edit: 1), text: "your schedule", count: 0
  end

  test "the draft's steps line up with the controller's" do
    assert_equal Onboarding::Flow.phase("signup"), OnboardingDraft::SIGNUP_STEP
    assert_equal Onboarding::Flow.phase(Onboarding::Flow.keys.last), User::ONBOARDING_STEPS
    assert_equal Onboarding::Flow.phase("prize"), OnboardingDraft::PRIZE_STEP
  end
end
