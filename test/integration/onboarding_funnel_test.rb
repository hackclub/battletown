require "test_helper"
require_relative "../support/hackatime_helper"

# The quiz-funnel screens: the reveal before sign-in, the arrival after it. Set ONBOARDING_FUNNEL_SHOTS to a folder to also
# save each rendered page there (for looking at it in a browser: these steps need an account).
class OnboardingFunnelTest < ActionDispatch::IntegrationTest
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

  def make_boss(name: "Funnel Boss", hp_hours: 100)
    today = Date.current
    friday = today - ((today.wday - 5) % 7)
    Boss.create!(name: name, art_key: "placeholder", hp_seconds: hp_hours * 3600, starts_on: friday, ends_on: friday + 6)
  end

  def save_shot(name)
    dir = ENV["ONBOARDING_FUNNEL_SHOTS"]
    File.write(File.join(dir, "#{name}.html"), response.body) if dir.present?
  end

  test "the sign-up step is a pledge built from the answers, with one hold-to-sign button that sends the same sign-up request" do
    visitor_to_reveal
    walk_quiz_to("signup")
    get onboarding_step_path("signup")
    assert_response :success
    assert_select "h1", "Here's your plan"
    assert_select ".pledge__text", /\AI'll code 1 hour a day .+, and get my .+ by \w+ \d+\.\z/
    assert_select ".pledge__text .pledge__mark", 3 # the pace with when, the prize, the date
    assert_no_match(/\bmake\b/, css_select(".pledge__text").first.text) # no "make ..." clause: onboarding asks nothing about the project
    assert_select ".pledge__rules a[href='#{coding_time_docs_path}'][target=_blank][rel=noopener][data-shop-item-dialog-param=pledge-rules-dialog]", "rules"
    assert_select "dialog#pledge-rules-dialog[data-controller=modal]" do # the rules open in the site's pop-up, so reading them keeps people in onboarding
      assert_select "h2", "What counts as coding time"
      assert_select ".prose li", /Only time tracked with Hackatime/
    end
    assert_select ".pledge__signature .pledge__name", 0 # nobody has signed yet; the line keeps its room
    assert_select "form[action='/auth/hack_club'][method=post][data-turbo=false] button.slab-btn", /Hold to sign with Hack Club/
    assert_select "button.slab-btn", 1
    %w[reveal__plan reveal__boss celebration__summary checks].each { |gone| assert_select ".#{gone}", 0 }
    save_shot("pledge")
  end

  test "with no pace the pledge makes no promise about hours, and with a pace but no prize it names none" do
    helpers = ApplicationController.helpers
    helpers.define_singleton_method(:answers) { {} }
    none = Struct.new(:pace, :prize).new(nil, nil)
    assert_equal "I'll show up and code.", helpers.onboarding_pledge_sentence(none).to_str.gsub(/<[^>]+>/, "")
    no_prize = Struct.new(:pace, :prize).new(120, nil)
    assert_equal "I'll code 2 hours a day.", CGI.unescapeHTML(helpers.onboarding_pledge_sentence(no_prize).to_str.gsub(/<[^>]+>/, ""))
  end
  test "the date in the pledge is the one the dashboard's plan line gives a new person, give or take the day counted from" do
    visitor_to_reveal(pace: "120")
    walk_quiz_to("signup")
    get onboarding_step_path("signup")
    shown = css_select(".pledge__text .pledge__mark").last.text.squish

    sign_in_as User.new(hca_uid: "ident!reveal1")
    user = User.find_by!(hca_uid: "ident!reveal1")
    presenter = Dashboard::Presenter.new(user: user)
    date = Date.strptime(presenter.prize_pace.plan[/around (\d+ \w+)/, 1], "%d %b")
    dashboard_date = Date.new(presenter.today_date.year, date.month, date.day)
    # the pledge counts day one as today ("by"); the dashboard's "around" line counts from tomorrow: at most a day apart
    assert_includes [ 0, 1 ], (dashboard_date - Date.parse("#{shown} #{presenter.today_date.year}")).to_i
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
