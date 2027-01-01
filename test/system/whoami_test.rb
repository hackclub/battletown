require "application_system_test_case"

# Browser behavior of the whoami check (app/javascript/controllers/whoami_*.js), against the test-only stub route. They run in CI's Chrome;
# locally Chrome 158 may fail at teardown.
class WhoamiSystemTest < ApplicationSystemTestCase
  setup do
    @config = Rails.configuration.x.hca
    @was = [ @config.whoami_enabled, @config.whoami_url ]
    @config.whoami_enabled = true
  end

  teardown { @config.whoami_enabled, @config.whoami_url = @was }

  def stub!(mode) = @config.whoami_url = "/test_support/whoami/#{mode}"

  test "signed in at Hack Club: the buttons read as log in and send the sign-in request" do
    stub!("signed_in")
    visit root_path
    assert_selector ".lc-hero .cta[data-whoami-state='login'] .cta__label", text: "Log in with Hack Club"
    assert_selector ".lc-dock .cta[data-whoami-state='login']", text: "Log in with Hack Club", visible: :all
    assert_no_selector ".lc-hero .lc-bar__input", wait: 0 # a known visitor has no email to give
    assert_no_text "Sign up for free stickers"
    assert_empty page.all("form#whoami-login-form input", visible: :all).map { |i| i[:name] } - [ "authenticity_token" ]
    # Nothing from whoami is posted to us: the click is the ordinary sign-in request (OmniAuth's request phase, here a redirect to the callback).
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: "ident!whoami-sys", extra: { raw_info: {} })
    first(".lc-hero .cta").click
    assert_no_current_path "/"
  ensure
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "signed out, an error, or a slow answer change nothing" do
    %w[signed_out error slow].each do |mode|
      stub!(mode)
      visit root_path
      sleep 2.6 if mode == "slow" # past both the 1.5 s limit and the stub's delay: still no late jump
      sleep 0.4
      assert_selector ".lc-hero .cta .cta__label", text: "Sign up", wait: 1
      assert_no_selector ".cta[data-whoami-state='login']", wait: 0
    end
  end

  # One click advances each single-choice step (no Continue); the quiz questions in between are answered with their first option.
  def walk_to_the_pledge
    visit "/onboarding/age"
    30.times do
      break if page.has_current_path?("/onboarding/signup", wait: 0.3)
      if page.has_selector?(".transition", wait: 0.3)
        page.has_selector?(".transition--welcome", wait: 0) ? find(".transition--welcome").click : sleep(0.5)
      elsif page.has_selector?("label.choice", wait: 0.3)
        path = page.current_path
        find("label.choice", match: :first).click
        assert_no_current_path path, wait: 8
      elsif page.has_button?("Continue", wait: 0.3)
        click_button "Continue"
      end
    end
    assert_current_path "/onboarding/signup", wait: 8
  end

  test "the pledge writes the first name on the signature line (the sign-up screen has no hold to fill, so it is simply there)" do
    stub!("signed_in")
    walk_to_the_pledge
    assert_selector ".pledge__signature .pledge__signed-name", text: "Ada"
  end

  test "with no name known the signature line stays empty" do
    stub!("signed_out")
    walk_to_the_pledge
    sleep 0.5
    assert_no_selector ".pledge__signed-name", wait: 0
  end

  test "a very long name is cut to 40 characters" do
    stub!("signed_in_long")
    walk_to_the_pledge
    assert_selector ".pledge__signed-name", text: /\AA{1,40}\z/
  end
end
