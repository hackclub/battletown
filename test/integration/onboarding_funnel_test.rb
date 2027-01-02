require "test_helper"
require_relative "../support/hackatime_helper"

# The quiz-funnel screens: the reveal before sign-in, the arrival after it. Set ONBOARDING_FUNNEL_SHOTS to a folder to also
# save each rendered page there (for looking at it in a browser: these steps need an account).
class OnboardingFunnelTest < ActionDispatch::IntegrationTest
  setup { travel_to Time.utc(2026, 12, 1, 12) } # the pace grid shrinks as the event ends; the real clock would change the choices daily
  include HackatimeHelper
  setup { OmniAuth.config.test_mode = true }

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def step(name, params = {})
    walk_quiz_to(name) unless %w[age prize].include?(name)
    patch(onboarding_step_path(name), params: { user: params })
  end

  def visitor_to_reveal(pace: "60")
    step("age", age_group: "teen")
    step("prize", prize_key: "tshirt")
    step("schedule", coding_day_names: User::DAYS, coding_time: "18:00", time_zone: "UTC", pace_minutes: pace)
    walk_quiz_to("signup")
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def save_shot(name)
    dir = ENV["ONBOARDING_FUNNEL_SHOTS"]
    File.write(File.join(dir, "#{name}.html"), response.body) if dir.present?
  end

  test "the sign-up step is a pledge built from the answers, with one plain sign-up button (no hold)" do
    travel_to Time.utc(2026, 12, 8, 12) # the pace stops and finish dates depend on days left in the program; pin the clock
    visitor_to_reveal
    walk_quiz_to("signup")
    get onboarding_step_path("signup")
    assert_response :success
    assert_select "h1", "Here's your plan"
    assert_select ".pledge__text", /\AI'll code 1 hour a day in the morning, and get my .+ by \w+ \d+\.\z/
    assert_select ".pledge__text .pledge__mark", 3 # the pace, the prize, the date
    assert_select ".pledge__rules a[href='#{coding_time_docs_path}'][target=_blank][rel=noopener][data-shop-item-dialog-param=pledge-rules-dialog]", "rules"
    assert_select "dialog#pledge-rules-dialog[data-controller=modal]"
    # The pop-up is the docs' own text, so the rules cannot drift from /docs: every rule the docs state is in it, and its links open in a new tab.
    dialog = css_select("dialog#pledge-rules-dialog").first.text.squish
    assert_includes dialog, "What counts as coding time"
    assert_includes dialog, "Shipping and review"
    assert_includes dialog, "the project has to be mostly your own work"
    assert_includes dialog, "If more than a third of your coded time is AI, the ship is rejected."
    assert_includes dialog, "Never add extra hours"
    assert_includes dialog, "before the program started does not count"
    assert_includes dialog, "A link to play it."
    assert_includes dialog, "A README."
    assert_select "dialog#pledge-rules-dialog a[href]:not([target=_blank])", 0
    assert_select ".hero__stickers"
    assert_select ".pledge__stickers", /Free stickers when you sign up!/
    assert_select ".pledge__signature .pledge__name", 0
    assert_select "form[action='/auth/hack_club'][method=post][data-turbo=false] button.slab-btn", /\ASign up with Hack Club\z/
    assert_select "button.slab-btn", 1
    assert_select "[data-controller~=pledge-hold], .pledge__hold, .pledge__fill", 0 # a click signs up; nothing to hold
    assert_select ".pledge__terms", /By signing up you agree to/
    %w[reveal__plan reveal__boss celebration__summary checks].each { |gone| assert_select ".#{gone}", 0 }
    save_shot("pledge")
  end

  test "the last step has no pledge, only the way in" do
    visitor_to_reveal
    sign_in_as User.new(hca_uid: "ident!arrive1")
    user = User.find_by!(hca_uid: "ident!arrive1")
    user.update!(display_name: "Ada Lovelace")
    connect_hackatime(user, uid: "9101")
    get onboarding_step_path("account")
    assert_redirected_to onboarding_step_path("found")
    patch onboarding_step_path("found"), params: { user: { heard_about: "A friend" } }
    get onboarding_step_path("celebrate")
    assert_response :success
    assert_select ".pledge__text", 0
    assert_select "button", "Enter Battletown"
    assert_select ".arrival, .reveal__boss, .celebration__summary", 0
    save_shot("arrival")
  end
end
