require "test_helper"

# POST /nps and POST /nps/dismiss: the in-app half of the survey (flags nps and nps_prompt). Signed-in participants only; the same
# Nps::Submit and Nps::Dismiss rules as the Slack page.
class NpsResponsesTest < ActionDispatch::IntegrationTest
  JSON_HEADERS = { "ACCEPT" => "application/json" }.freeze

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded) # onboarded 2026-11-10: the first ask is long due
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    Flipper.enable(:nps)
    Flipper.enable(:nps_prompt)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def window(user = @user) = Nps::Cadence.verdict(user, state: NpsState.find_by(user_id: user.id)).window_date

  # A score needs some text, so a form with neither box given carries a line in "How can we improve?". Pass `improve: nil` for none at all.
  def form(user = @user, score: 9, window_date: window(user), **extra)
    texts = extra.slice(:doing_well, :improve).presence || { improve: "More bosses." }
    { nps: { score: score }.merge(texts.compact), window: Nps::WindowToken.generate(user, window_date) }.merge(extra.except(:doing_well, :improve))
  end

  def answer(user = @user, headers: {}, **options) = post(nps_responses_path, params: form(user, **options), headers: JSON_HEADERS.merge(headers))

  def with_forgery_protection
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  # --- the flags ---

  test "with nps_prompt off both routes are a plain 404 and nothing is stored" do
    sign_in_as @user
    without_feature(:nps_prompt) do
      answer
      assert_response :not_found
      post nps_dismiss_path, headers: JSON_HEADERS
      assert_response :not_found
    end
    assert_equal 0, NpsResponse.count
    assert_nil NpsState.find_by(user_id: @user.id)
  end

  test "with nps off the routes also answer 404, even though nps_prompt is on" do
    sign_in_as @user
    without_feature(:nps) do
      answer
      assert_response :not_found
      post nps_dismiss_path, headers: JSON_HEADERS
      assert_response :not_found
    end
    assert_equal 0, NpsResponse.count
  end

  # --- who ---

  test "signed out: JSON gets a 401 and a browser goes to the front page, and nothing is stored" do
    post nps_responses_path, params: { nps: { score: 9 } }, headers: JSON_HEADERS
    assert_response :unauthorized
    post nps_dismiss_path, headers: JSON_HEADERS
    assert_response :unauthorized
    post nps_responses_path, params: { nps: { score: 9 } }
    assert_redirected_to root_path
    assert_equal 0, NpsResponse.count
  end

  test "staff, simulated players and people who have not finished onboarding get a 404" do
    [ User.create!(hca_uid: "sim!endpoint", onboarded_at: Time.utc(2026, 11, 1)), users(:new_user) ].each do |person|
      sign_in_as person
      answer(person, window_date: Date.new(2026, 11, 2))
      assert_response :not_found
      post nps_dismiss_path, headers: JSON_HEADERS
      assert_response :not_found
    end
    assert_equal 0, NpsResponse.count
  end

  # --- answering ---

  test "an answer is saved for the signed-in person from the Orpheus dialog, and JSON says created" do
    sign_in_as @user
    # Frozen, so a second boundary between the request and the assertion cannot make the stamp differ from "now".
    freeze_time do
      answer(doing_well: "The bosses are fun.", improve: "More coins.")
      assert_response :created
      assert_equal({ "status" => "created" }, response.parsed_body)
      row = NpsResponse.sole
      assert_equal [ @user.id, 9, "orpheus", "The bosses are fun.", "More coins." ], [ row.user_id, row.score, row.source, row.doing_well, row.improve ]
      assert_equal Time.current.to_i, NpsState.find_by!(user_id: @user.id).last_answered_at.to_i
    end
  end

  test "the phone strip is its own source, and an unknown source becomes orpheus" do
    sign_in_as @user
    answer(source: "strip")
    assert_equal "strip", NpsResponse.sole.source
    NpsResponse.delete_all
    NpsState.delete_all
    answer(source: "slack_dm")
    assert_equal "orpheus", NpsResponse.sole.source, "a person cannot claim to be the Slack channel from the app"
  end

  test "a double click is one row and the second answer is 200 already" do
    sign_in_as @user
    answer
    assert_response :created
    answer(score: 1)
    assert_response :ok
    assert_equal({ "status" => "already" }, response.parsed_body)
    assert_equal [ 9 ], NpsResponse.pluck(:score)
  end

  test "a score alone is refused as feedback (422, nothing stored); with either answer it is saved" do
    sign_in_as @user
    answer(score: 1, improve: nil)
    assert_response :unprocessable_content
    assert_equal [ "feedback", Nps::Submit::FEEDBACK_MESSAGE ], response.parsed_body.values_at("error", "message")
    assert_equal 0, NpsResponse.count
    answer(score: 1, doing_well: "The bosses.")
    assert_response :created
    assert_equal [ 1, "The bosses.", nil ], NpsResponse.sole.then { |row| [ row.score, row.doing_well, row.improve ] }
  end

  test "the scale is 1 to 10 for new answers: 1 and 10 are taken, 0 and 11 are not" do
    sign_in_as @user
    answer(score: 0)
    assert_response :unprocessable_content, "0 was a box on the old scale; it is not one now"
    assert_equal "score", response.parsed_body["error"]
    answer(score: 11)
    assert_response :unprocessable_content
    assert_equal 0, NpsResponse.count
    answer(score: 10)
    assert_response :created
    assert_equal [ 10 ], NpsResponse.pluck(:score)
    NpsResponse.delete_all
    NpsState.delete_all
    answer(score: 1)
    assert_response :created
    assert_equal [ 1 ], NpsResponse.pluck(:score)
  end

  test "the pop-up's send is one request: the score with what was typed; the score with no text keys at all is refused" do
    sign_in_as @user
    post nps_responses_path, params: { window: Nps::WindowToken.generate(@user, window), nps: { score: "8" }, source: "orpheus" }, headers: JSON_HEADERS
    assert_response :unprocessable_content
    assert_equal 0, NpsResponse.count
    post nps_responses_path, params: { window: Nps::WindowToken.generate(@user, window), nps: { score: "8", doing_well: "The bosses.", improve: "More prizes." }, source: "orpheus" }, headers: JSON_HEADERS
    assert_response :created
    assert_equal [ 8, "The bosses.", "More prizes." ], NpsResponse.sole.then { |row| [ row.score, row.doing_well, row.improve ] }
  end

  test "Send with both questions left empty (blank or only spaces, as a plain form post sends them) stores nothing" do
    sign_in_as @user
    post nps_responses_path, params: { window: Nps::WindowToken.generate(@user, window), nps: { score: "6", doing_well: "", improve: "  " }, source: "orpheus" }, headers: JSON_HEADERS
    assert_response :unprocessable_content
    assert_equal "feedback", response.parsed_body["error"]
    assert_equal 0, NpsResponse.count
    assert_nil NpsState.find_by(user_id: @user.id)&.last_answered_at
  end

  test "sending twice (a double click, a second tab) stores one score and the second is 200 already" do
    sign_in_as @user
    token = Nps::WindowToken.generate(@user, window)
    post nps_responses_path, params: { window: token, nps: { score: "7", doing_well: "kept" } }, headers: JSON_HEADERS
    assert_response :created
    post nps_responses_path, params: { window: token, nps: { score: "7", doing_well: "kept" } }, headers: JSON_HEADERS
    assert_response :ok
    post nps_responses_path, params: { window: token, nps: { score: "3", improve: "changed" } }, headers: JSON_HEADERS
    assert_response :ok
    assert_equal [ [ 7, "kept", "changed" ] ], NpsResponse.pluck(:score, :doing_well, :improve), "one score; the second tab's new words are kept"
  end

  test "an invalid score or an answer over 300 characters is a 422 with a message, and nothing is stored" do
    sign_in_as @user
    [ 0, 11, -1, "abc", "", "5.5", "010" ].each do |score|
      answer(score: score)
      assert_response :unprocessable_content, score.inspect
      assert_equal "Pick a number from 1 to 10.", response.parsed_body["message"]
      assert_equal "score", response.parsed_body["error"]
    end
    answer(improve: "x" * 301)
    assert_response :unprocessable_content
    assert_equal "length", response.parsed_body["error"]
    assert_equal 0, NpsResponse.count
  end

  test "a stale or made-up window cannot answer: no value, a tampered one, another person's and an expired one are 422" do
    sign_in_as @user
    good = Nps::WindowToken.generate(@user, window)
    [ nil, "", "a" * 40, good[0..-2] + (good[-1] == "a" ? "b" : "a"), Nps::WindowToken.generate(users(:new_user), window),
      Nps::WindowToken.generate(@user, window, now: Time.current - 2.hours) ].each do |bad|
      post nps_responses_path, params: { nps: { score: 9 }, window: bad }, headers: JSON_HEADERS
      assert_response :unprocessable_content, bad.inspect
      assert_equal "window", response.parsed_body["error"]
    end
    assert_equal 0, NpsResponse.count
  end

  test "a form for a window that is no longer due answers 200 already and stores nothing when there is no scored entry today" do
    sign_in_as @user
    stale = Nps::WindowToken.generate(@user, window)
    NpsState.create!(user: @user, last_answered_at: Time.current - 1.hour)
    post nps_responses_path, params: { nps: { score: 9, improve: "More bosses." }, window: stale }, headers: JSON_HEADERS
    assert_response :ok
    assert_equal 0, NpsResponse.count
  end

  test "odd parameter shapes do not raise" do
    sign_in_as @user
    post nps_responses_path, params: { nps: { score: [ "9" ], doing_well: { a: "b" } }, window: Nps::WindowToken.generate(@user, window) }, headers: JSON_HEADERS
    assert_response :unprocessable_content
    post nps_responses_path, params: { nps: "nonsense", window: Nps::WindowToken.generate(@user, window) }, headers: JSON_HEADERS
    assert_response :unprocessable_content
    assert_equal 0, NpsResponse.count
  end

  test "without JavaScript a plain form post answers and goes back with a thank-you" do
    sign_in_as @user
    post nps_responses_path, params: form(score: 8), headers: { "HTTP_REFERER" => shop_url }
    assert_redirected_to shop_url
    assert_equal "Thanks! Your answer was sent.", flash[:notice]
    assert_equal [ 8 ], NpsResponse.pluck(:score)
    post nps_responses_path, params: form(score: "x"), headers: { "HTTP_REFERER" => shop_url }
    assert_redirected_to shop_url
    assert_equal "Pick a number from 1 to 10.", flash[:alert]
  end

  # --- dismissing ---

  test "dismissing sends Orpheus away until the next round: 204, one write, and a retry is a no-op" do
    sign_in_as @user
    post nps_dismiss_path, params: { via: "shoo" }, headers: JSON_HEADERS
    assert_response :no_content
    state = NpsState.find_by!(user_id: @user.id)
    assert_equal [ 1, 0 ], [ state.dismissals_in_a_row, NpsResponse.count ]
    post nps_dismiss_path, headers: JSON_HEADERS
    assert_response :no_content
    assert_equal 1, state.reload.dismissals_in_a_row
    assert_tracked(:nps_prompt_dismissed, via: "shoo", streak: "1")
  end

  test "dismissing before the first ask is due changes nothing" do
    @user.update_columns(onboarded_at: Time.current - 2.hours)
    sign_in_as @user
    post nps_dismiss_path, headers: JSON_HEADERS
    assert_response :no_content
    assert_equal 0, NpsState.find_by(user_id: @user.id)&.dismissals_in_a_row.to_i
  end

  test "a plain dismiss post goes back with a notice" do
    sign_in_as @user
    post nps_dismiss_path, headers: { "HTTP_REFERER" => shop_url }
    assert_redirected_to shop_url
    assert_equal "Orpheus is gone until the next round.", flash[:notice]
  end

  # --- CSRF and logs ---

  test "both routes refuse a missing CSRF token when protection is on" do
    sign_in_as @user
    with_forgery_protection do
      post nps_responses_path, params: form
      assert_response :unprocessable_content
      post nps_dismiss_path
      assert_response :unprocessable_content
    end
    assert_equal 0, NpsResponse.count
  end

  test "the free text and the signed window are not written to the request log" do
    sign_in_as @user
    io = StringIO.new
    old = ActionController::Base.logger
    ActionController::Base.logger = ActiveSupport::Logger.new(io)
    begin
      answer(doing_well: "UNIQUE-WELL-111", improve: "UNIQUE-IMPROVE-222")
    ensure
      ActionController::Base.logger = old
    end
    assert_includes io.string, "Parameters:"
    assert_not_includes io.string, "UNIQUE-WELL-111"
    assert_not_includes io.string, "UNIQUE-IMPROVE-222"
    assert_not_includes io.string, Nps::WindowToken.generate(@user, window)[0, 30]
  end

  test "the free text is not in the SQL log either: the insert shows the bind values filtered" do
    sign_in_as @user
    io = StringIO.new
    old = ActiveRecord::Base.logger
    ActiveRecord::Base.logger = ActiveSupport::Logger.new(io)
    begin
      answer(doing_well: "SQL-WELL-333", improve: "SQL-IMPROVE-444")
    ensure
      ActiveRecord::Base.logger = old
    end
    assert_response :created
    assert_includes io.string, "INSERT INTO \"nps_responses\"" # the statement was logged, so the absence below means something
    assert_not_includes io.string, "SQL-WELL-333"
    assert_not_includes io.string, "SQL-IMPROVE-444"
  end

  test "a plain form post from another site goes to the dashboard, never back to that site" do
    sign_in_as @user
    post nps_responses_path, params: form(score: 8), headers: { "HTTP_REFERER" => "https://evil.example/phish" }
    assert_redirected_to dashboard_path
    post nps_dismiss_path, headers: { "HTTP_REFERER" => "https://evil.example/phish" }
    assert_redirected_to dashboard_path
  end

  test "the throttles are named for the person and the address and cover both routes" do
    names = Rack::Attack.throttles.keys
    assert_includes names, "nps/user"
    assert_includes names, "nps/ip"
    sign_in_as @user
    freeze_throttle_window
    Rack::Attack.enabled = true
    begin
      11.times { post nps_dismiss_path, headers: JSON_HEADERS.merge("REMOTE_ADDR" => "10.9.8.7") }
      assert_response :too_many_requests
    ensure
      Rack::Attack.enabled = false
      Rack::Attack.cache.store.clear
    end
  end

  # --- the survey is in-app only ---

  test "the in-app endpoints work while the old Slack survey page is gone (404, with or without a token that used to be valid)" do
    sign_in_as @user
    answer(score: 8)
    assert_response :created
    get "/feedback/#{'a' * 40}"
    assert_response :not_found
    post "/feedback/#{'a' * 40}", params: { nps: { score: "9" } }
    assert_response :not_found
    assert_equal [ 8 ], NpsResponse.pluck(:score)
  end

  test "the slack_dm source cannot be claimed from the app, and no NPS message is ever queued by answering or dismissing" do
    sign_in_as @user
    answer(source: "slack_dm")
    assert_equal "orpheus", NpsResponse.sole.source
    NpsResponse.delete_all
    NpsState.delete_all
    post nps_dismiss_path, headers: JSON_HEADERS
    assert_response :no_content
    assert_equal 0, Notification.where(kind: "nps_prompt").count
  end

  # --- where the answer was given from ---

  test "an answer stores the visit the signed-in session already has, found and never started" do
    sign_in_as @user
    get "/dashboard", headers: browser_headers("Referer" => "https://www.google.com/")
    visit = AnalyticsVisit.find_by!(visit_key: session[:av])

    answer(@user, headers: browser_headers)
    assert_response :created
    assert_equal visit.id, NpsResponse.sole.analytics_visit_id
    assert_equal 1, AnalyticsVisit.count
  end

  test "an answer from a request with no live visit, or from one that sent Do Not Track, stores none and starts none" do
    sign_in_as @user
    answer(@user)
    assert_response :created
    assert_nil NpsResponse.sole.analytics_visit_id
    assert_equal 0, AnalyticsVisit.count

    NpsResponse.delete_all
    NpsState.find_by(user_id: @user.id).update!(last_answered_at: nil)
    get "/dashboard", headers: browser_headers
    assert_equal 1, AnalyticsVisit.count
    post nps_responses_path, params: form(@user), headers: JSON_HEADERS.merge(browser_headers("DNT" => "1"))
    assert_nil NpsResponse.sole.analytics_visit_id
  end
end
