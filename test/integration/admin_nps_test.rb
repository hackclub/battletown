require "test_helper"
require_relative "../support/airtable_stub_helper"

# /admin/nps (flag nps): aggregate results for staff, free text without names, the logged "show who wrote this", the cadence and Airtable
# sync panels (counts only) and the two audited outbox buttons.
class AdminNpsTest < ActionDispatch::IntegrationTest
  include AirtableStubHelper

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Zed Writer-Person", onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    Flipper.enable(:nps)
    ENV.delete("AIRTABLE_TOKEN") # Unified cannot be read unless a test says so: the page then shows Battletown's own figures
  end

  teardown do
    Airtable::Config.reset!
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def sign_in_admin
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    sign_in_as @admin
  end

  def answer(user, score, comment = nil, at: Time.current, window: nil)
    NpsResponse.create!(user: user, score: score, comment: comment, answered_at: at, prompt_window_date: window || at.to_date)
  end

  # --- the numbers come from the Unified YSWS DB ---

  def unified_row(score, email, at: Time.current)
    fields = { @config.field(:program) => [ @config.program_record_id ], @config.field(:email) => email, @config.field(:answered_at) => at.utc.iso8601(3) }
    fields[@config.field(:score)] = score unless score.nil?
    @fake.seed(fields)
  end

  def read_unified_from_fake
    Airtable::Config.instance_variable_set(:@current, @config)
    ENV["AIRTABLE_TOKEN"] = FakeAirtable::TOKEN
  end

  test "the scores are read from the Unified DB, not Battletown's own table, with a note on rows that have no score" do
    answer(@teen, 1) # Battletown's own copy says one detractor; Unified's rows below must win
    [ 10, 10, 9, 8 ].each_with_index { |score, index| unified_row(score, "p#{index}@example.com") }
    unified_row(nil, "feedback-only@example.com")
    read_unified_from_fake
    sign_in_admin

    get admin_nps_path

    assert_response :success
    assert_select "#nps-source", text: /read from the Unified YSWS Projects DB/
    assert_select "#nps-source", text: /1 row there has no score/
    assert_select ".admin-nps__score", text: "+75" # (3 promoters - 0 detractors) / 4
    assert_select "dd", text: "4" # answers: the unscored row is not an answer
    assert_no_match(/p0@example\.com|feedback-only@example\.com/, response.body, "no email on the page")
  end

  test "the views and the 14-day table use Unified's rows too, and a second look inside the cache window asks Airtable nothing" do
    unified_row(9, "a@example.com", at: 2.days.ago)
    unified_row(2, "a@example.com", at: 1.day.ago)
    unified_row(10, "b@example.com", at: 20.days.ago)
    read_unified_from_fake
    sign_in_admin

    get admin_nps_path(view: "latest")
    assert_select ".admin-nps__score", text: "0" # a: newest is 2 (detractor), b: 10 (promoter) -> 50 - 50
    assert_select "h2", text: /Latest answer per person/
    get admin_nps_path(view: "10d")
    assert_select ".admin-nps__score", text: "0" # a's two answers in 10 days: one promoter, one detractor

    assert_equal 1, @fake.requests.size, "one read of Unified served all three views"
  end

  test "when Unified cannot be read the page shows Battletown's own figures and says so" do
    answer(@teen, 10)
    ENV["AIRTABLE_TOKEN"] = FakeAirtable::TOKEN
    Airtable::Config.instance_variable_set(:@current, @config)
    @fake.on_get { |_request, _fake| [ 401, { "error" => { "type" => "AUTHENTICATION_REQUIRED" } } ] }
    sign_in_admin

    get admin_nps_path

    assert_response :success
    assert_select "#nps-source", text: /could not be read just now \(unauthorized\)/
    assert_select ".admin-nps__score", text: "+100"
  end

  test "with no token the page still loads, from Battletown's own figures" do
    answer(@teen, 3)
    sign_in_admin

    get admin_nps_path

    assert_response :success
    assert_select "#nps-source", text: /no_token/
    assert_select ".admin-nps__score", text: "-100"
  end

  # --- who can see it ---

  test "signed-out visitors and non-admins get a 404 on every NPS admin route" do
    comment = answer(@teen, 3, "private words")
    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    [ nil, @admin, @teen ].each do |visitor|
      delete logout_path if visitor
      sign_in_as(visitor) if visitor
      get admin_nps_path
      assert_response :not_found
      post admin_nps_reveal_path(comment)
      assert_response :not_found
    end
    assert_equal 0, AdminAuditEvent.count, "a refused request logs nothing"
  end

  test "with the flag off even an admin gets a 404, and the dashboard shows no link" do
    sign_in_admin
    without_feature(:nps) do
      get admin_nps_path
      assert_response :not_found
      post admin_nps_reveal_path(answer(@teen, 3, "words"))
      assert_response :not_found
      get admin_root_path
      assert_select "a[href^=?]", "/admin/nps", count: 0
    end
    assert_equal 0, AdminAuditEvent.count
  end

  test "an admin sees the dashboard link while the flag is on" do
    sign_in_admin
    get admin_root_path
    assert_select "a[href=?]", admin_nps_path, text: "NPS survey"
  end

  # --- the page ---

  test "an empty page says no answers and is orange admin UI" do
    sign_in_admin
    get admin_nps_path
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select ".admin-only"
    assert_select "h1", "NPS survey"
    assert_select ".admin-nps__score", "No answers"
    assert_select ".empty", "No free-text answers yet."
    assert_select "table.admin-table tbody tr", Nps::Stats::TREND_DAYS
  end

  test "it shows the aggregate NPS, the counts and the 14 day trend" do
    now = Time.current
    [ 10, 9, 9, 8, 7, 3 ].each_with_index { |score, i| answer(User.create!(hca_uid: "nps-#{i}-#{SecureRandom.hex(3)}"), score, at: now - i.hours) }
    sign_in_admin
    get admin_nps_path
    # 3 promoters, 2 passives, 1 detractor of 6: (3 - 1) / 6 = 33
    assert_select ".admin-nps__score", "+33"
    assert_select "dl.admin-stat" do
      assert_select "dd", text: "6"
      assert_select "dd", text: "3"
    end
    assert_select "table caption", /last|NPS by day/
  end

  test "comments are listed without who wrote them, escaped, newest first" do
    answer(@teen, 2, "older <script>alert(1)</script>", at: 2.days.ago)
    answer(users(:new_user), 9, nil, at: 1.day.ago, window: Date.current - 1) # no comment: not listed
    answer(@admin, 10, "newer words", at: 1.hour.ago)
    sign_in_admin
    get admin_nps_path
    assert_select ".admin-nps__comment", 2
    assert_select ".admin-nps__comment:first-child .admin-nps__text", "newer words"
    assert_not_includes response.body, "<script>alert(1)"
    assert_includes response.body, "&lt;script&gt;alert(1)&lt;/script&gt;"
    assert_not_includes response.body, "Zed Writer-Person"
    assert_not_includes response.body, @teen.hca_uid
    assert_not_includes response.body, @teen.slack_id.to_s if @teen.slack_id.present?
    assert_select "form[action=?] button", admin_nps_reveal_path(NpsResponse.find_by(comment: "newer words")), text: "Show who wrote this"
    assert_equal 0, AdminAuditEvent.count, "just looking at the page logs nothing"
  end

  # --- show who wrote this ---

  test "the reveal shows the display name for that one comment and writes a log row with no content or name" do
    wanted = answer(@teen, 2, "I am confused about coins")
    other = answer(@admin, 8, "a different comment", at: 1.hour.ago, window: Date.current - 3)
    sign_in_admin
    assert_difference -> { AdminAuditEvent.count }, 1 do
      post admin_nps_reveal_path(wanted)
    end
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select ".admin-only"
    assert_select "strong", /Zed Writer-Person/
    assert_select ".admin-nps__text", "I am confused about coins"
    assert_not_includes response.body, "a different comment"
    assert_not_includes response.body, @teen.email.to_s if @teen.email.present?

    log = AdminAuditEvent.sole
    assert_equal [ @admin.id, "nps_comment_author_viewed", "NpsResponse", wanted.id ], [ log.actor_id, log.action, log.subject_type, log.subject_id ]
    dumped = log.attributes.values.join(" ")
    assert_no_match(/Zed|confused|coins/, dumped)
    assert_not_equal other.id, log.subject_id
  end

  test "the reveal links to the person's Slack profile when they have a Slack ID, and shows no link when they do not" do
    wanted = answer(@teen, 2, "I am confused about coins")
    sign_in_admin
    @teen.update_columns(slack_id: nil)
    post admin_nps_reveal_path(wanted)
    assert_response :success
    assert_select ".admin-nps__meta a", 0

    @teen.update_columns(slack_id: "U0TESTSLACK")
    post admin_nps_reveal_path(wanted)
    assert_select ".admin-nps__meta a[href=?]", "https://hackclub.slack.com/team/U0TESTSLACK", text: "Slack"
  end

  test "every reveal is logged, including a repeat" do
    wanted = answer(@teen, 2, "words")
    sign_in_admin
    2.times { post admin_nps_reveal_path(wanted) }
    assert_equal 2, AdminAuditEvent.where(subject_id: wanted.id).count
  end

  test "revealing a missing row or one without a comment is a 404 and logs nothing" do
    sign_in_admin
    post admin_nps_reveal_path(999_999)
    assert_response :not_found
    post admin_nps_reveal_path(answer(@teen, 5))
    assert_response :not_found
    assert_equal 0, AdminAuditEvent.count
  end

  test "a person with no display name shows a plain note" do
    @teen.update_columns(display_name: nil)
    sign_in_admin
    post admin_nps_reveal_path(answer(@teen, 2, "words"))
    assert_select "strong", /No display name on file/
  end

  test "the reveal button needs the CSRF token" do
    wanted = answer(@teen, 2, "words")
    sign_in_admin
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    begin
      post admin_nps_reveal_path(wanted)
      assert_response :unprocessable_content
      assert_equal 0, AdminAuditEvent.count
    ensure
      ActionController::Base.allow_forgery_protection = original
    end
  end

  # --- the two questions ---

  def two_answers(user, doing_well, improve, at: Time.current, window: nil)
    NpsResponse.create!(user: user, score: 8, source: "orpheus", doing_well: doing_well, improve: improve, answered_at: at, prompt_window_date: window || at.to_date)
  end

  test "both answers are listed under their question, escaped, without the author, and an older comment is labelled" do
    two_answers(@teen, "the <b>boss</b> fights", nil, at: 1.hour.ago)
    two_answers(@admin, nil, "more prizes", at: 2.hours.ago)
    answer(User.create!(hca_uid: "nps-old-#{SecureRandom.hex(3)}"), 5, "from the first survey", at: 3.hours.ago)
    sign_in_admin
    get admin_nps_path
    assert_select ".admin-nps__comment", 3
    assert_select ".admin-nps__comment:first-child .admin-nps__label", "What are we doing well?"
    assert_select ".admin-nps__comment:first-child .admin-nps__text", "the <b>boss</b> fights"
    assert_select ".admin-nps__comment:nth-child(2) .admin-nps__label", "How can we improve?"
    assert_select ".admin-nps__comment:nth-child(3) .admin-nps__label", "Older comment"
    assert_not_includes response.body, "the <b>boss</b>"
    assert_not_includes response.body, "Zed Writer-Person"
    assert_equal 0, AdminAuditEvent.count
  end

  test "the reveal shows both answers for that row and logs once" do
    wanted = two_answers(@teen, "the shop", "faster coins")
    sign_in_admin
    assert_difference -> { AdminAuditEvent.count }, 1 do
      post admin_nps_reveal_path(wanted)
    end
    assert_equal [ "What are we doing well?", "How can we improve?" ], css_select(".admin-nps__label").map(&:text)
    assert_equal [ "the shop", "faster coins" ], css_select(".admin-nps__text").map(&:text)
    assert_select "strong", /Zed Writer-Person/
    assert_no_match(/the shop|faster coins|Zed/, AdminAuditEvent.sole.attributes.values.join(" "))
  end

  test "an answer with a score and no words is not listed or revealable" do
    sign_in_admin
    wanted = two_answers(@teen, nil, nil)
    get admin_nps_path
    assert_select ".admin-nps__comment", 0
    post admin_nps_reveal_path(wanted)
    assert_response :not_found
  end

  test "an older entry of words with no score is listed as No score, and text added later the same day is marked with its time" do
    written = Time.utc(2026, 11, 20, 9, 15)
    added = Time.utc(2026, 11, 20, 14, 5)
    NpsResponse.create!(user: @teen, source: "link", improve: "faster coins / a dark mode", answered_at: written, prompt_window_date: written.to_date,
                        text_written_at: written, text_added_at: added) # from before a score was needed on every send
    once = two_answers(@admin, "the art", nil, at: Time.utc(2026, 11, 19, 8))
    sign_in_admin
    get admin_nps_path
    assert_select ".admin-nps__comment", 2
    assert_select ".admin-nps__comment:first-child" do
      assert_select ".admin-nps__text", "faster coins / a dark mode"
      assert_select ".badge", text: "No score"
      assert_select ".badge", text: "Text added later"
      assert_select "time[datetime='#{added.iso8601}']", "at 14:05 UTC"
    end
    assert_select ".admin-nps__comment:nth-child(2) .badge", text: "Text added later", count: 0
    assert_select ".admin-nps__comment:nth-child(2) .badge", text: "Score 8"
    assert_not_includes response.body, "Zed Writer-Person"

    post admin_nps_reveal_path(NpsResponse.find_by!(user_id: @teen.id))
    assert_select ".badge", text: "No score"
    assert_select ".badge", text: "Text added later"
    assert_nil once.reload.text_added_at
  end

  # --- all answers, or one per person ---

  test "the headline can switch to each person's latest answer in the last 30 days" do
    busy = User.create!(hca_uid: "nps-busy-#{SecureRandom.hex(3)}")
    other = User.create!(hca_uid: "nps-other-#{SecureRandom.hex(3)}")
    [ [ busy, 10, 5 ], [ busy, 10, 6 ], [ busy, 10, 7 ], [ busy, 2, 1 ], [ other, 9, 2 ] ].each_with_index do |(who, score, days_ago), index|
      NpsResponse.create!(user: who, score: score, answered_at: days_ago.days.ago, prompt_window_date: Date.current - 20 - index)
    end
    sign_in_admin
    get admin_nps_path
    assert_select "#nps-overall", "All time"
    assert_select ".admin-nps__score", "+60" # 4 promoters of 5 answers, 1 detractor... (4 - 1) / 5
    get admin_nps_path(view: "latest")
    assert_select "#nps-overall", /Latest answer per person/
    assert_select ".admin-nps__score", "0" # busy's newest is a 2 (detractor), other is a 9 (promoter): (1 - 1) / 2
    get admin_nps_path(view: "nonsense")
    assert_select "#nps-overall", "All time"
  end

  test "the headline can show every answer from the last 10 days" do
    busy = User.create!(hca_uid: "nps-ten-busy-#{SecureRandom.hex(3)}")
    other = User.create!(hca_uid: "nps-ten-other-#{SecureRandom.hex(3)}")
    [ [ busy, 10, 2 ], [ busy, 2, 4 ], [ other, 9, 9 ], [ other, 1, 12 ] ].each_with_index do |(who, score, days_ago), index|
      NpsResponse.create!(user: who, score: score, answered_at: days_ago.days.ago, prompt_window_date: Date.current - 40 - index)
    end
    sign_in_admin
    get admin_nps_path(view: "10d")
    assert_response :success
    assert_select "#nps-overall", "Last 10 days"
    assert_select ".admin-nps__views [aria-current]", "Last 10 days"
    assert_select ".admin-nps__views a", count: 2
    assert_select ".admin-nps__score", "+33" # 2 promoters, 1 detractor of 3: (2 - 1) / 3
    assert_select "[data-variant=admin-stat]", text: /Answers\s*3/
  end

  # --- the cadence panel ---

  test "the cadence panel shows the numbers for seeded people, and nothing about any one person" do
    User.where.not(id: @admin.id).update_all(onboarded_at: nil)
    here = User.create!(hca_uid: "nps-here-#{SecureRandom.hex(3)}", onboarded_at: 10.days.ago, email: "here-secret@example.test", display_name: "Hereperson Secret")
    away = User.create!(hca_uid: "nps-away-#{SecureRandom.hex(3)}", onboarded_at: 10.days.ago, email: "away-secret@example.test")
    NpsState.create!(user: away, dismissals_in_a_row: 3, last_dismissed_at: 6.days.ago)
    AnalyticsEvent.create!(name: "nps_prompt_shown", props: { "channel" => "orpheus", "nth" => "1" }, occurred_at: 1.day.ago, user: here)
    AnalyticsEvent.create!(name: "nps_prompt_dismissed", props: { "via" => "shoo", "streak" => "1" }, occurred_at: 1.day.ago, user: here)
    NpsResponse.create!(user: here, score: 9, source: "orpheus", answered_at: 1.day.ago, prompt_window_date: Date.current - 1)
    Flipper.enable(:nps_prompt)
    sign_in_admin
    get admin_nps_path
    assert_response :success
    assert_select "#nps-cadence"
    assert_select "dl[aria-labelledby=nps-now] [data-variant=admin-stat]", text: /Due now.*\s*1/m
    assert_select "dl[aria-labelledby=nps-now] [data-variant=admin-stat]", text: /On the longer wait.*\s*1/m
    assert_match(/no Slack message/, css_select("section[aria-labelledby=nps-cadence]").text.squish)
    assert_no_match(/Slack DM|on the platform/i, css_select("section[aria-labelledby=nps-cadence]").to_s)
    assert_select "dl[aria-labelledby=nps-week] [data-variant=admin-stat]", text: /Orpheus shown\s*1/
    assert_select "dl[aria-labelledby=nps-week] [data-variant=admin-stat]", text: /Sent Orpheus away\s*1/
    assert_select "dl[aria-labelledby=nps-week] [data-variant=admin-stat]", text: /Answers per prompt shown\s*100%/
    assert_select ".admin-nps__flags .badge", text: "nps_prompt: on"
    assert_select ".admin-nps__flags .badge", text: "nps_airtable: off"
    %w[here-secret away-secret Hereperson].each { |secret| assert_not_includes response.body, secret }
    assert_not_includes response.body, here.hca_uid
  end

  # --- the Airtable sync panel ---

  def sync_page
    sign_in_admin
    with_push_flags { get admin_nps_path }
    assert_response :success
  end

  test "the sync panel shows the counts, the token as yes or no, and holds no email, text or token" do
    read_unified_from_fake # the push has its token (and the page's read of Unified goes to the loopback stand-in)
    queued_answer(doing_well: "SECRETWELL", improve: "SECRETBETTER")
    queued_answer.update_columns(status: "sent", sent_at: 5.minutes.ago)
    refused = queued_answer(status: "failed", attempts: 2, last_error_code: "invalid_value")
    unsure = queued_answer(status: "needs_review", attempts: 3, last_error_code: "ambiguous_no_lookup")
    emails = User.where(id: NpsResponse.select(:user_id)).pluck(:email)
    sync_page
    assert_select "#nps-airtable"
    assert_select ".admin-nps__panel .badge", text: "Push switch: on"
    assert_select ".admin-nps__panel .badge", text: "Token: yes"
    assert_select ".admin-nps__panel .badge", text: "Base and table: set"
    assert_select "[data-variant=admin-stat]", text: /Waiting\s*1/
    assert_select "[data-variant=admin-stat]", text: /Sent\s*1/
    assert_select "[data-variant=admin-stat]", text: /Refused by Airtable\s*1/
    assert_select "[data-variant=admin-stat]", text: /Needs a person to look\s*1/
    assert_select "th[scope=row]", text: "##{refused.id}"
    assert_select "th[scope=row]", text: "##{unsure.id}"
    assert_select "td code", text: "bt-nps-#{unsure.push_key}"
    assert_equal 4, emails.size
    panels = css_select("#nps-cadence, #nps-airtable").map(&:to_s).join
    [ *emails, "SECRETWELL", "SECRETBETTER", "Player Example", FakeAirtable::TOKEN ].each { |secret| assert_not_includes panels, secret, secret }
    assert_not_includes response.body, FakeAirtable::TOKEN
  end

  test "with no token the page says so and the pending count stays visible" do
    ENV.delete("AIRTABLE_TOKEN")
    queued_answer
    sync_page
    assert_select ".admin-nps__panel .badge", text: "Token: no"
    assert_select ".alert[data-variant~=boxed]", /no token/i
    assert_select "[data-variant=admin-stat]", text: /Waiting\s*1/
  end

  test "with the push switched off the page says so and shows no stop notice" do
    sign_in_admin
    get admin_nps_path
    assert_select ".admin-nps__panel .badge", text: "Push switch: off"
    assert_select ".alert[data-variant~=boxed]", 0
  end

  test "a stopped push shows why, in words" do
    read_unified_from_fake
    Nps::AirtablePush.write_halt(:schema_drift, "x", Time.current)
    sync_page
    assert_select ".alert[data-variant~=boxed]", /missing or was renamed/
  end

  # --- the audited buttons ---

  test "retry puts every refused answer back in the queue, after writing one audit row with a count and no personal data" do
    queued_answer(status: "failed", attempts: 3, last_error_code: "invalid_value")
    queued_answer(status: "failed", attempts: 1, last_error_code: "invalid_value")
    kept = queued_answer(status: "sent", sent_at: 1.minute.ago)
    sync_page
    assert_select "form[action=?] button", admin_nps_airtable_retry_path, text: "Retry refused answers"
    assert_difference -> { AdminAuditEvent.count }, 1 do
      post admin_nps_airtable_retry_path
    end
    assert_redirected_to admin_nps_path
    event = AdminAuditEvent.sole
    assert_equal [ @admin.id, "nps_airtable_retry", { "failed" => 2 } ], [ event.actor_id, event.action, event.metadata ]
    assert_equal({ "pending" => 2, "sent" => 1 }, NpsAirtablePush.group(:status).count)
    assert_equal "sent", kept.reload.status
    assert_empty @fake.requests, "a retry changes Battletown's outbox only"
    follow_redirect!
    assert_match(/2 answers back in the queue/, response.body)
  end

  test "retry with nothing refused still logs and says so" do
    sign_in_admin
    assert_difference -> { AdminAuditEvent.count }, 1 do
      post admin_nps_airtable_retry_path
    end
    follow_redirect!
    assert_match(/Nothing was waiting/, response.body)
  end

  test "if the audit row cannot be written the answers are not requeued" do
    queued_answer(status: "failed", last_error_code: "invalid_value")
    sign_in_admin
    stub_method(AdminAudit, :record!, ->(**) { raise ActiveRecord::RecordInvalid }) do
      post admin_nps_airtable_retry_path
      assert_response :unprocessable_content
    end
    assert_equal "failed", NpsAirtablePush.sole.status
  end

  test "settling a doubtful answer: in Airtable marks it sent, not in Airtable allows one more create, each with an audit row first" do
    found = queued_answer(status: "needs_review", attempts: 4, last_error_code: "ambiguous_no_lookup")
    lost = queued_answer(status: "needs_review", attempts: 4, last_error_code: "exhausted")
    sync_page
    assert_select "form[action=?] button", admin_nps_airtable_resolve_path(id: found.id, outcome: "sent"), text: "It is in Airtable"
    assert_select "form[action=?] button", admin_nps_airtable_resolve_path(id: lost.id, outcome: "missing"), text: "It is not in Airtable"

    assert_difference -> { AdminAuditEvent.where(action: "nps_airtable_resolve").count }, 2 do
      post admin_nps_airtable_resolve_path(id: found.id, outcome: "sent")
      post admin_nps_airtable_resolve_path(id: lost.id, outcome: "missing")
    end
    assert_equal [ "sent", nil ], [ found.reload.status, found.last_error_code ]
    assert_not_nil found.sent_at
    assert_equal [ "pending", 0, nil ], [ lost.reload.status, lost.attempts, lost.in_flight_at ]
    events = AdminAuditEvent.where(action: "nps_airtable_resolve").order(:id)
    assert_equal [ [ "NpsAirtablePush", found.id, { "outcome" => "sent" } ], [ "NpsAirtablePush", lost.id, { "outcome" => "missing" } ] ],
                 events.map { |event| [ event.subject_type, event.subject_id, event.metadata ] }
    assert_empty @fake.requests, "settling a row changes Battletown's outbox only"
  end

  test "only a row that needs a person can be settled, and an unknown outcome is a 404 that logs nothing" do
    sent = queued_answer(status: "sent", sent_at: 1.minute.ago)
    waiting = queued_answer
    unsure = queued_answer(status: "needs_review", last_error_code: "exhausted")
    sign_in_admin
    [ [ sent.id, "missing" ], [ waiting.id, "sent" ], [ 999_999, "sent" ], [ unsure.id, "later" ], [ unsure.id, nil ] ].each do |id, outcome|
      post admin_nps_airtable_resolve_path(id: id, outcome: outcome)
      assert_response :not_found, "#{id} #{outcome.inspect}"
    end
    assert_equal [ "sent", "pending", "needs_review" ], [ sent.reload.status, waiting.reload.status, unsure.reload.status ]
    assert_equal 0, AdminAuditEvent.count
  end

  test "the new buttons are admin-only, flag-gated and need the CSRF token" do
    unsure = queued_answer(status: "needs_review", last_error_code: "exhausted")
    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    sign_in_as(@admin)
    post admin_nps_airtable_retry_path
    assert_response :not_found
    post admin_nps_airtable_resolve_path(id: unsure.id, outcome: "sent")
    assert_response :not_found

    sign_in_admin
    without_feature(:nps) do
      post admin_nps_airtable_retry_path
      assert_response :not_found
      post admin_nps_airtable_resolve_path(id: unsure.id, outcome: "sent")
      assert_response :not_found
    end
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    begin
      post admin_nps_airtable_retry_path
      assert_response :unprocessable_content
    ensure
      ActionController::Base.allow_forgery_protection = original
    end
    assert_equal [ 0, "needs_review" ], [ AdminAuditEvent.count, unsure.reload.status ]
  end

  # --- the dashboard card ---

  test "the dashboard card shows the score, and turns red with words only when the push needs a look" do
    answer(@teen, 10)
    sign_in_admin
    get admin_root_path
    assert_select "a.admin-tile[href=?]", admin_nps_path(view: "latest"), text: /100\s*NPS\s*1 person, last 30 days/m
    assert_select "a.admin-tile[data-variant~=alert]", 0
    queued_answer(status: "failed", last_error_code: "invalid_value")
    get admin_root_path
    assert_select "a.admin-tile[data-variant~=alert][data-variant~=score][href=?]", admin_nps_path(view: "latest", anchor: "nps-airtable"), text: /NPS.*1 Airtable sync problem/m
  end

  test "the dashboard card shows a dash before anyone has answered" do
    sign_in_admin
    get admin_root_path
    assert_select "a.admin-tile[href=?]", admin_nps_path(view: "latest"), text: /no score yet\s*NPS\s*0 people, last 30 days/m
  end

  test "the dashboard has a 10-day card: every recent answer, older ones left out, never red" do
    answer(@teen, 10, at: 2.days.ago)
    answer(@teen, 3, at: 1.day.ago, window: 1.day.ago.to_date)
    answer(@teen, 2, at: 20.days.ago)
    queued_answer(status: "failed", last_error_code: "invalid_value")
    sign_in_admin
    get admin_root_path
    assert_select "a.admin-tile[href=?]", admin_nps_path(view: "10d"), text: /0\s*NPS, 10 days\s*2 answers/m
    assert_select "a.admin-tile[data-variant~=alert][href=?]", admin_nps_path(view: "10d"), 0
  end

  test "the 10-day card shows a dash with no recent answers" do
    answer(@teen, 9, at: 20.days.ago)
    sign_in_admin
    get admin_root_path
    assert_select "a.admin-tile[href=?]", admin_nps_path(view: "10d"), text: /no score yet\s*NPS, 10 days\s*0 answers/m
  end

  test "the dashboard card does not read the outbox while the survey flag is off" do
    queued_answer(status: "failed", last_error_code: "invalid_value")
    sign_in_admin
    without_feature(:nps) do
      get admin_root_path
      assert_select "a.admin-tile[href^=?]", admin_nps_path, 0
    end
  end

  # --- where answers came from ---

  def visit_for(user, at: 1.hour.ago, **tags) = AnalyticsVisit.create!(visit_key: SecureRandom.urlsafe_base64(16), user: user, started_at: at, **tags)

  test "each card says where it was answered and where the person came from, a guess says so, and the view's tally counts them" do
    ShortLink.create!(slug: "slack-dm", utm_source: "slack", utm_medium: "dm", utm_campaign: "launch", destination_path: "/")
    stored = two_answers(@teen, "the bosses", nil, at: 3.hours.ago)
    stored.update!(source: "strip", analytics_visit_id: visit_for(@teen, utm_source: "slack", utm_medium: "dm", utm_campaign: "launch", in_app: "slack").id)
    guessed_user = User.create!(hca_uid: "nps-guess-#{SecureRandom.hex(3)}")
    two_answers(guessed_user, nil, "more prizes", at: 2.hours.ago).update!(source: "link")
    visit_for(guessed_user, at: 5.hours.ago, referrer_kind: "search")
    nothing = User.create!(hca_uid: "nps-none-#{SecureRandom.hex(3)}")
    two_answers(nothing, nil, "a dark mode", at: 1.hour.ago)
    sign_in_admin

    get admin_nps_path
    assert_response :success
    assert_select ".admin-nps__comment", 3
    assert_select ".admin-nps__comment:nth-child(3) .admin-nps__origin" do # the oldest card: the stored visit
      assert_select ".badge", text: "Phone strip"
      assert_select ".badge", text: "Short link /slack-dm"
      assert_select ".badge", text: "Slack browser"
      assert_select ".admin-nps__guess", count: 0
    end
    assert_select ".admin-nps__comment:nth-child(2) .admin-nps__origin" do
      assert_select ".badge", text: "Feedback page"
      assert_select ".admin-nps__guess", text: "Probably via"
      assert_select ".badge", text: "From search"
    end
    assert_select ".admin-nps__comment:nth-child(1) .admin-nps__origin .badge", count: 1 # answered on, and nothing else known

    assert_select "#nps-origins"
    assert_select "section[aria-labelledby=nps-origins] table", 2
    assert_select "section[aria-labelledby=nps-origins] th[scope=row]", text: "Short link /slack-dm"
    assert_select "section[aria-labelledby=nps-origins] th[scope=row]", text: "From search"
    assert_select "section[aria-labelledby=nps-origins] th[scope=row]", text: "Unknown"
    assert_select "section[aria-labelledby=nps-origins] .admin-dashboard__note", text: /1 of these/
    assert_equal 0, NpsResponse.where.not(analytics_visit_id: nil).where.not(id: stored.id).count, "the guess is not stored"
  end

  test "the tally follows the chosen view" do
    old = two_answers(@teen, "old", nil, at: 20.days.ago)
    old.update!(source: "orpheus")
    two_answers(User.create!(hca_uid: "nps-new-#{SecureRandom.hex(3)}"), nil, "new", at: 1.day.ago).update!(source: "link")
    sign_in_admin

    get admin_nps_path(view: "10d")
    assert_select "section[aria-labelledby=nps-origins] th[scope=row]", text: "Feedback page"
    assert_select "section[aria-labelledby=nps-origins] th[scope=row]", text: "Orpheus prompt", count: 0

    get admin_nps_path
    assert_select "section[aria-labelledby=nps-origins] th[scope=row]", text: "Orpheus prompt"

    get admin_nps_path(view: "latest")
    assert_response :success
  end
end
