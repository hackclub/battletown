require "test_helper"

# /feedback/:token, the public one-click survey page behind the `nps` flag.
class NpsFeedbackTest < ActionDispatch::IntegrationTest
  DATE = Date.new(2026, 11, 12)

  setup do
    @user = users(:onboarded)
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    Flipper.enable(:nps)
  end

  teardown do
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
  end

  def token(user = @user, date = DATE, now: Time.current) = Nps::Token.generate(user, date, now: now)

  def answer!(token_value, score: 9, doing_well: nil, improve: nil)
    post feedback_path(token_value), params: { nps: { score: score, doing_well: doing_well, improve: improve } }
  end

  def with_forgery_protection
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  # --- the flag ---

  test "with the flag off the page and the answer are a 404 and nothing is stored" do
    value = token
    without_feature(:nps) do
      get feedback_path(value)
      assert_response :not_found
      post feedback_path(value), params: { nps: { score: 9 } }
      assert_response :not_found
    end
    assert_equal 0, NpsResponse.count
  end

  # --- the page ---

  test "a signed-out visitor with a good link sees the rating form and nothing personal" do
    get feedback_path(token)
    assert_response :success
    assert_select "title", "Quick question - Battletown"
    assert_select "h1", "Quick question"
    assert_select "fieldset legend", /How likely are you to recommend Battletown/
    assert_select "input[type=radio][name='nps[score]']", 11
    (0..10).each { |value| assert_select "input#nps_score_#{value}[value='#{value}']" }
    assert_select ".toggle__label", text: /\A0/
    assert_select "label[for=nps_doing_well]", "What are we doing well? (optional)"
    assert_select "label[for=nps_improve]", "How can we improve? (optional)"
    assert_select "textarea[name='nps[doing_well]'][maxlength='300']"
    assert_select "textarea[name='nps[improve]'][maxlength='300']"
    assert_select "textarea[name='nps[comment]']", 0
    assert_select ".field__hint", /Your answers and your email address go to the Hack Club team/
    assert_select ".nps__ends", /Not likely.*Very likely/m
    assert_no_match(/#{Regexp.escape(@user.display_name.to_s)}/, response.body) if @user.display_name.present?
    assert_no_match(/#{Regexp.escape(@user.email.to_s)}/, response.body) if @user.email.present?
    assert_no_match(/#{Regexp.escape(@user.slack_id.to_s)}/, response.body) if @user.slack_id.present?
    assert_select "a[href=?]", dashboard_path, count: 0
  end

  test "the page is kept out of caches, search engines and the Referer header" do
    get feedback_path(token)
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "same-origin", response.headers["Referrer-Policy"]
    assert_match(/noindex/, response.headers["X-Robots-Tag"])
  end

  # Decision (final integration pass): the app-wide Referrer-Policy stays strict-origin-when-cross-origin. The survey page alone
  # uses same-origin, the strictest value that still lets the browser send an Origin header on the form POST (no-referrer makes
  # Chrome send "Origin: null", which Rails refuses). Every other entry point (Slack link to this page, crew invite, unsubscribe
  # link, sign-in and Hackatime callbacks) is a GET and needs no Origin, so they keep the global value or stricter.
  test "only the survey page departs from the app-wide referrer policy, and no page is looser than the default" do
    Flipper.enable(:team)
    Flipper.enable(:email)
    default = "strict-origin-when-cross-origin"
    [ "/", "/onboarding/age", "/auth/failure" ].each do |path|
      get path
      assert_equal default, response.headers["Referrer-Policy"], path
    end
    get "/team/join/#{Team.new_token}"
    assert_includes [ default, nil ], response.headers["Referrer-Policy"].presence || nil
    get feedback_path(token)
    assert_equal "same-origin", response.headers["Referrer-Policy"]
    get "/email/unsubscribe/anything"
    assert_equal "no-referrer", response.headers["Referrer-Policy"], "the unsubscribe POST is exempt from CSRF, so Origin: null is harmless there"
  end

  test "a bad link of any kind gets the same page and reveals nothing" do
    good = token
    bad_links = [ "a" * 40, good[0..-2] + (good[-1] == "a" ? "b" : "a"), good.sub(/\A./, "Z"), token(now: Time.current - 8.days),
                  token(User.new.tap { |u| u.id = 999_999_999 }) ]
    pages = bad_links.map do |link|
      get feedback_path(link)
      assert_response :not_found
      assert_select "h1", "This link isn't working"
      assert_select "input[type=radio]", 0
      css_select("main").first.to_s
    end
    assert_equal 1, pages.uniq.size, "every kind of bad link renders the identical page"
    post feedback_path(bad_links.first), params: { nps: { score: 9 } }
    assert_response :not_found
    assert_equal 0, NpsResponse.count
  end

  test "the link works on the last day and not after it" do
    get feedback_path(token(now: Time.current - 7.days + 1.hour))
    assert_response :success
    get feedback_path(token(now: Time.current - 7.days - 1.hour))
    assert_response :not_found
  end

  test "a token signed for another purpose does not open the page" do
    other = ActiveSupport::MessageVerifier.new(Rails.application.key_generator.generate_key(Nps::Token::SALT), digest: "SHA256", serializer: JSON, url_safe: true)
    get feedback_path(other.generate({ "u" => @user.id, "w" => DATE.iso8601 }, purpose: "session", expires_in: 1.day))
    assert_response :not_found
  end

  # --- answering ---

  test "a score alone is saved for the person and window in the token, and a thank-you is shown" do
    freeze_time do
      answer!(token, score: 9)
      assert_response :success
      assert_select "h1", "Thanks for telling us!"
      response_row = NpsResponse.sole
      assert_equal [ @user.id, 9, nil, nil, "slack_dm", DATE, Time.current ],
                   [ response_row.user_id, response_row.score, response_row.doing_well, response_row.improve, response_row.source, response_row.prompt_window_date, response_row.answered_at ]
      assert_equal Time.current, NpsState.find_by!(user_id: @user.id).last_answered_at, "the 3-day clock restarts"
    end
  end

  test "the two answers are stored as plain text, and the legacy comment is never written" do
    value = token
    answer!(value, score: 4, doing_well: "  <script>alert(1)</script>\n  <b>hi</b> & bye ", improve: "  Faster\tpages  ")
    row = NpsResponse.sole
    assert_equal [ "<script>alert(1)</script> <b>hi</b> & bye", "Faster pages", nil ], [ row.doing_well, row.improve, row.comment ]
    assert_not_includes response.body, "<script>alert(1)"
  end

  test "an old form that still posts a single comment saves the score and drops the comment" do
    post feedback_path(token), params: { nps: { score: "6", comment: "legacy words" } }
    assert_response :success
    row = NpsResponse.sole
    assert_equal [ 6, nil, nil, nil ], [ row.score, row.doing_well, row.improve, row.comment ]
  end

  test "a score outside 0 to 10 or not a number is refused with a message and nothing is stored" do
    value = token
    [ "11", "-1", "abc", "", "5.5", "1e1", "05" ].each do |score|
      answer!(value, score: score, doing_well: "keep this text", improve: "and this")
      assert_response :unprocessable_content, score.inspect
      assert_select ".alert", /Pick a number from 0 to 10/
      assert_select "textarea", /keep this text/
      assert_select "textarea", /and this/
    end
    post feedback_path(value), params: {}
    assert_response :unprocessable_content
    assert_equal 0, NpsResponse.count
  end

  test "an answer over 300 characters is refused, exactly 300 is fine" do
    value = token
    answer!(value, score: 7, improve: "x" * 301)
    assert_response :unprocessable_content
    assert_select ".alert", /300 characters/
    assert_equal 0, NpsResponse.count
    answer!(value, score: 7, doing_well: "w" * 300, improve: "x" * 300)
    assert_response :success
    assert_equal [ 300, 300 ], [ NpsResponse.sole.doing_well.length, NpsResponse.sole.improve.length ]
  end

  test "odd parameter shapes do not raise" do
    value = token
    post feedback_path(value), params: { nps: { score: [ "9" ], doing_well: { a: "b" } } }
    assert_response :unprocessable_content
    post feedback_path(value), params: { nps: "nonsense" }
    assert_response :unprocessable_content
    assert_equal 0, NpsResponse.count
  end

  test "a second use of the link shows you already answered, changes nothing and shows no answer" do
    value = token
    answer!(value, score: 10, doing_well: "first words")
    answer!(value, score: 0, doing_well: "second words")
    assert_response :success
    assert_select "h1", "Thanks, you already answered"
    assert_equal [ 10, "first words" ], [ NpsResponse.sole.score, NpsResponse.sole.doing_well ]
    get feedback_path(value)
    assert_select "h1", "Thanks, you already answered"
    assert_no_match(/first words|second words/, response.body)
    assert_select "input[type=radio]", 0
  end

  test "a lost race on the unique index is the same already answered page" do
    value = token
    NpsResponse.create!(user: @user, score: 5, answered_at: Time.current, prompt_window_date: DATE)
    original = NpsResponse.method(:exists?)
    calls = 0
    NpsResponse.define_singleton_method(:exists?) do |*args|
      calls += 1
      calls == 1 ? false : original.call(*args)
    end
    begin
      answer!(value, score: 1)
    ensure
      NpsResponse.define_singleton_method(:exists?, original)
    end
    assert_select "h1", "Thanks, you already answered"
    assert_equal 5, NpsResponse.sole.score
  end

  test "a window that opened after the answer is a new survey for the same person" do
    first = Time.utc(2026, 11, 12, 13)
    travel_to(first) { answer!(token(@user, DATE, now: first), score: 8) }
    later = first + 3.days
    travel_to(later) { answer!(token(@user, DATE + 3, now: later), score: 6) }
    assert_equal [ 6, 8 ], NpsResponse.pluck(:score).sort
  end

  test "an older link still inside its lifetime cannot take a second answer once the person answered, in either order" do
    answer!(token(@user, DATE + 2), score: 8)
    answer!(token(@user, DATE), score: 1, doing_well: "again")
    assert_select "h1", "Thanks, you already answered"
    answer!(token(@user, DATE + 4), score: 2)
    assert_select "h1", "Thanks, you already answered"
    assert_equal [ 8 ], NpsResponse.pluck(:score), "one answer per prompt, whichever DM was opened"
    assert_nil NpsResponse.sole.doing_well

    other = users(:new_user)
    answer!(token(other, DATE), score: 3)
    assert_equal [ 3, 8 ], NpsResponse.pluck(:score).sort, "someone else's answer never counts against this person"
  end

  test "a signed-in person can answer too, and cannot use it to read or change anyone else's answer" do
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: users(:new_user).hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
    answer!(token(@user), score: 7)
    assert_equal [ @user.id ], NpsResponse.pluck(:user_id), "the answer belongs to the person in the token, not the signed-in person"
  ensure
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  # --- CSRF ---

  test "an answer without the CSRF token is refused when protection is on, and works with it" do
    with_forgery_protection do
      value = token
      post feedback_path(value), params: { nps: { score: 9 } }
      assert_response :unprocessable_content
      assert_equal 0, NpsResponse.count

      get feedback_path(value)
      form_token = css_select("form.nps__form input[name=authenticity_token]").first["value"]
      post feedback_path(value), params: { authenticity_token: form_token, nps: { score: 9 } }
      assert_response :success
      assert_equal 1, NpsResponse.count
    end
  end

  # --- logs ---

  test "the free text is not written to the request log" do
    io = StringIO.new
    old = ActionController::Base.logger
    ActionController::Base.logger = ActiveSupport::Logger.new(io)
    begin
      answer!(token, score: 3, doing_well: "UNIQUE-WELL-TEXT-987", improve: "UNIQUE-IMPROVE-TEXT-654")
    ensure
      ActionController::Base.logger = old
    end
    assert_includes io.string, "Parameters:"
    assert_not_includes io.string, "UNIQUE-WELL-TEXT-987"
    assert_not_includes io.string, "UNIQUE-IMPROVE-TEXT-654"
  end

  # --- the cadence ---

  test "an answer through the link restarts the 3-day clock, so Orpheus is not due and no DM is queued" do
    answer!(token, score: 9)
    state = NpsState.find_by!(user_id: @user.id)
    assert_not Nps::Cadence.verdict(@user, state: state, now: Time.current + 2.days).due?
  end

  test "answering in the app first makes the link say you already answered, and no second row is made" do
    Nps::Submit.call(user: @user, score: 7, source: "orpheus", window_date: Nps::Cadence.verdict(@user, state: nil).window_date)
    get feedback_path(token)
    assert_select "h1", "Thanks, you already answered"
    answer!(token, score: 1)
    assert_equal [ 7 ], NpsResponse.pluck(:score)
  end
end
