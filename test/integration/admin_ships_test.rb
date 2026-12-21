require "test_helper"
require_relative "../support/ships_test_support"

class AdminShipsTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  NOW = Time.utc(2026, 11, 10, 12)

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false

    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Casey Teen", email: "casey@example.com", slack_id: "U0CASEY", created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1),
                         onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @project = make_project(@teen, name: "Cow Game")
    (7..9).each { |day| code(@teen, D[day], HOUR) }
    @ship = submit_ship(@project, demo_url: "https://play.example.com/cows")
  end

  teardown do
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

  def make_admin(user) = ENV["ADMIN_HCA_UIDS"] = user.hca_uid

  def sign_in_admin
    make_admin(@admin)
    sign_in_as @admin
  end

  def second_ship
    other = make_project(@teen, name: "Website", hackatime: "website")
    code(@teen, D[9], HOUR, hackatime: "website")
    submit_ship(other)
  end

  # --- access ---

  test "signed-out visitors get a 404 on every ships route and nothing changes" do
    [ "/admin/ships", "/admin/ships/#{@ship.id}" ].each do |path|
      get path
      assert_response :not_found
    end
    patch "/admin/ships/#{@ship.id}/approve"
    assert_response :not_found
    patch "/admin/ships/#{@ship.id}/reject", params: { reason_note: "no" }
    assert_response :not_found
    assert_equal "submitted", @ship.reload.status
    assert_equal 0, CoinTransaction.count
  end

  test "non-admins get the same 404 and cannot decide a ship, including the ship's own owner" do
    make_admin(users(:onboarded))
    [ @teen ].each do |user|
      sign_in_as user
      missing = (get("/definitely-not-a-page") && response.body)
      get "/admin/ships"
      assert_response :not_found
      assert_equal missing, response.body
      get "/admin/ships/#{@ship.id}"
      assert_response :not_found
      patch "/admin/ships/#{@ship.id}/approve"
      assert_response :not_found
      patch "/admin/ships/#{@ship.id}/reject", params: { reason_note: "no" }
      assert_response :not_found
    end
    assert_equal "submitted", @ship.reload.status
    assert_equal 0, CoinTransaction.count
  end

  test "drafts are never listed or shown to staff" do
    draft_project = make_project(@teen, name: "Draft thing", hackatime: "draft-thing")
    code(@teen, D[9], HOUR, hackatime: "draft-thing")
    draft = submit_ship(draft_project, submit: false)
    sign_in_admin
    get "/admin/ships"
    assert_not_includes response.body, "Draft thing"
    get "/admin/ships/#{draft.id}"
    assert_response :not_found
    patch "/admin/ships/#{draft.id}/approve"
    assert_response :not_found
    assert_equal "draft", draft.reload.status
  end

  # --- the queue ---

  test "the queue lists the waiting ships, oldest first, with a status filter and counts, in orange admin UI with no email" do
    @ship.update_columns(submitted_at: 1.day.ago)
    older = second_ship.tap { |ship| ship.update_columns(submitted_at: 3.days.ago) }
    done_project = make_project(@teen, name: "Finished thing", hackatime: "finished")
    code(@teen, D[9], HOUR, hackatime: "finished")
    done = submit_ship(done_project).tap { |ship| ship.update_columns(status: "rejected", rejection_reason: "x", reviewed_at: Time.current, submitted_at: 6.days.ago) }
    sign_in_admin

    get "/admin/ships"
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select ".review-page h1", "Ship review queue"
    assert_select ".ship-card__player", text: "Casey Teen"
    assert_equal [ "Website", "Cow Game" ], css_select(".ship-card__project").map(&:text)
    assert_select "a.ship-card[href=?]", "/admin/ships/#{older.id}"
    assert_select "nav.admin-filters a[aria-current=page]", text: "Waiting (2)"
    assert_select "nav.admin-filters a", text: "All (3)"
    assert_select ".ship-card__badges .badge", text: "Waiting 3 days"
    assert_select ".ship-card__badges .badge[data-variant=warning]", text: "Waiting 24 h"
    assert_not_includes response.body, "casey@example.com"
    assert_not_includes response.body, "U0CASEY"

    get "/admin/ships", params: { status: "all" }
    assert_equal [ "Website", "Cow Game", "Finished thing" ], css_select(".ship-card__project").map(&:text)
    assert_select "a.ship-card[href=?]", "/admin/ships/#{done.id}"
    assert_select "nav.admin-filters a[aria-current=page]", text: "All (3)"
    get "/admin/ships", params: { status: "rejected" }
    assert_select ".ship-card", 1
    assert_select "nav.admin-filters a[aria-current=page]", text: "Rejected (1)"
    get "/admin/ships", params: { status: "bogus" }
    assert_select ".ship-card", 2
    assert_select "nav.admin-filters a[aria-current=page]", text: "Waiting (2)"
  end

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  # `count` more waiting ships, each by its own teen on their own project (copies of @ship's columns).
  def more_ships(count)
    count.times do |n|
      teen = User.create!(hca_uid: "queue-#{n}-#{SecureRandom.hex(3)}", display_name: "Queue Teen #{n}")
      project = make_project(teen, name: "Queue #{n}", hackatime: "queue-#{n}")
      Ship.insert!(@ship.attributes.except("id").merge("user_id" => teen.id, "project_id" => project.id))
    end
  end

  test "the queue is the same handful of queries for 1 ship and for 21 (no query per ship, teen or project)" do
    sign_in_admin
    get "/admin/ships" # warm up
    few = count_queries { get "/admin/ships" }
    more_ships(20)
    assert_equal few, count_queries { get "/admin/ships" }
    assert_select ".ship-card", 21
    assert_operator few, :<=, 9
  end

  test "the admin dashboard links to the queue with the waiting count" do
    sign_in_admin
    get "/admin"
    assert_select "a.admin-tile[href=?]", "/admin/ships", text: /1\s+Ships waiting/
    assert_select ".admin-total", text: /1\s+waiting/
  end

  # --- one ship ---

  test "a ship page shows the teen, verification, project, links, window, hours, streak context and other ships" do
    DailyResult.create!(user: @teen, local_date: D[8], raw_seconds: 3600, quick_met: true, goal_met: true, streak_15: 8, goal_streak: 8,
                        freeze_available: true, bonus_bps: 1500)
    previous = make_project(@teen, name: "Old thing", hackatime: "old-thing")
    code(@teen, D[3], HOUR, hackatime: "old-thing")
    old = submit_ship(previous).tap { |ship| ship.update_columns(status: "approved", approved_seconds: HOUR, reviewed_at: Time.current) }
    sign_in_admin

    travel_to(NOW) { get "/admin/ships/#{@ship.id}" }
    assert_response :success
    assert_select ".admin-only h1", "Review: Cow Game"
    assert_select ".snapshot__realname", text: /Casey Teen/
    assert_select ".snapshot-warn[title*='Needs submission'][title*='Coins stay locked until verified']"
    assert_select ".btn[data-variant~=icon-link][href=?]", REPO
    assert_select ".btn[data-variant~=icon-link][href=?]", "https://play.example.com/cows"
    assert_select ".snapshot-hackatime", text: /space-farm/
    assert_select ".hours-graph__title", text: /3 h coded/
    assert_select ".hours-graph__bar", 3
    assert_select ".hours-graph__note", text: /8 days, 15% bonus, freeze available/
    assert_select ".snapshot-card", 1, "this teen's other projects no longer have their own table"
    assert_select ".admin-warning", 0
    assert_select "form[action=?] input[type=submit][value=Approve]", "/admin/ships/#{@ship.id}/approve"
    assert_select "form[action=?] select[name=reason_preset] option", "/admin/ships/#{@ship.id}/reject", count: Ships::Config.current.reject_reasons.size + 1
    assert_select "form[action=?] select[name=reason_preset] option", "/admin/ships/#{@ship.id}/request_changes", count: Ships::Config.current.changes_needed_reasons.size + 1
    assert_not_includes response.body, "casey@example.com"
    assert_equal 1, response.body.scan("U0CASEY").size, "the Slack id appears only in the link behind the Slack icon"
    assert_select "a[href=?]", "https://hackclub.slack.com/team/U0CASEY"
  end

  test "a ship page warns when some streak days are not final yet and offers Approve anyway" do
    sign_in_admin
    travel_to(Time.utc(2026, 11, 9, 12)) { get "/admin/ships/#{@ship.id}" } # Nov 9 settles on Nov 10 at 06:00
    assert_select ".admin-warning", text: /Bonus coins for Nov 9 will not be included/
    assert_select "input[type=submit][value='Approve anyway']"
  end

  # --- deciding ---

  test "approving with the default hours credits the coins once and says so on the way to the (empty) queue" do
    sign_in_admin
    # Follow the redirect inside the same pinned day: the session cookie expires 30 days after its last use.
    travel_to NOW do
      patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "" }
      assert_redirected_to "/admin/ships"
      follow_redirect!
    end
    assert_select ".toast[data-category='notice']", text: /Approved\. Credited 30 coins plus 1 streak bonus coin\. The queue is empty/
    @ship.reload
    assert_equal "approved", @ship.status
    assert_equal 3 * HOUR, @ship.approved_seconds
    assert_equal @admin, @ship.reviewer
    assert_nil @ship.claimed_by_id
    assert_equal({ base: 30, bonus: 1, quests: 0, total: 31 }, @ship.coin_breakdown)
    assert_equal 31, Coins::Balance.total(@teen)
    travel_to(NOW) { get "/admin/ships/#{@ship.id}" }
    assert_select ".hours-graph__note", text: /30 base \+ 1 streak bonus = 31 coins/
    assert_select "form[action$='/approve']", 0
    assert_select ".admin-queue", 0
  end

  test "approving with a message to the player stores it, audits it, and shows it to staff afterwards" do
    sign_in_admin
    travel_to NOW do
      patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "", approval_message: "  i love this so much,\ngood work!  " }
      assert_redirected_to "/admin/ships"
    end
    @ship.reload
    assert_equal "approved", @ship.status
    assert_equal "i love this so much,\ngood work!", @ship.approval_message
    audit = AdminAuditEvent.where(action: "ship_approved").sole.metadata
    assert_equal @ship.approval_message.length, audit["approval_note_chars"], "the trail keeps the length, never the free text"
    assert_not_includes audit.values.map(&:to_s).join(" "), "love this"
    travel_to(NOW) { get "/admin/ships/#{@ship.id}" }
    assert_select ".hours-graph__note", text: /Message to the player: i love this so much,\s*good work!/
  end

  test "approving with the message box empty, or no message field at all, works as it always did" do
    sign_in_admin
    travel_to NOW do
      patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "", approval_message: "" }
      assert_redirected_to "/admin/ships"
    end
    assert_equal "approved", @ship.reload.status
    assert_nil @ship.approval_message
    assert_equal 31, Coins::Balance.total(@teen)
  end

  test "a message over the limit sends the page back with what was typed and decides nothing" do
    sign_in_admin
    too_long = "z" * (Ship::APPROVAL_MESSAGE_MAX + 1)
    travel_to NOW do
      patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "", approval_message: too_long }
    end
    assert_response :unprocessable_content
    assert_select ".toast[data-category='error']", text: /message to the player can be up to #{Ship::APPROVAL_MESSAGE_MAX} characters/
    assert_select "#ship-approval-message[value=?]", too_long
    assert_equal "submitted", @ship.reload.status
    assert_nil @ship.approval_message
  end

  test "the review page autosave keeps the approval message apart from the note, and the page puts both back" do
    sign_in_admin
    travel_to NOW do
      patch "/admin/ships/#{@ship.id}/draft", params: { outcome: "approve", note: "- Fix the demo link", approval_message: "Lovely work!", answers: { name: "yes" } }
      assert_response :success
      get "/admin/ships/#{@ship.id}"
    end
    assert_equal({ "note" => "- Fix the demo link", "approval_message" => "Lovely work!" }, @ship.reload.review_draft.slice("note", "approval_message"))
    assert_select "[data-review-checklist-draft-value*=?]", "Lovely work!"
    assert_select "[data-review-checklist-draft-value*=?]", "Fix the demo link"
    assert_select "textarea#review-bar-note[maxlength=?]", Ship::REASON_MAX.to_s
    assert_select "input#ship-approval-message[form='ship-approve-form'][name='approval_message']"
    # A decision clears the draft, message included.
    travel_to(NOW) { patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "", approval_message: "Lovely work!" } }
    assert_equal({}, @ship.reload.review_draft)
  end

  test "approving with changes for next time stores them as to-dos, apart from the message, and the review page offers the box" do
    sign_in_admin
    travel_to NOW do
      get "/admin/ships/#{@ship.id}"
      assert_select "textarea#ship-next-time-todos[form='ship-approve-form'][name='next_time_todos']"
      assert_select "label[for='ship-next-time-todos']", text: "Changes for next time (optional)"
      patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "", approval_message: "so cool!", next_time_todos: "- Move the playable link to a GitHub release\n\n2. Add a README\u2028with a screenshot" }
      assert_redirected_to "/admin/ships"
    end
    @ship.reload
    assert_equal "approved", @ship.status
    assert_equal "so cool!", @ship.approval_message
    assert_equal [ "Move the playable link to a GitHub release", "Add a README\nwith a screenshot" ], @ship.next_time_todos
    assert_equal [], @ship.review_todos
    assert_equal 2, AdminAuditEvent.where(action: "ship_approved").sole.metadata["next_time_todos"]
  end

  test "too many things for next time sends the page back with what was typed and decides nothing" do
    sign_in_admin
    typed = (1..(Ship::TODO_MAX + 1)).map { |n| "Thing #{n}" }.join("\n")
    travel_to(NOW) { patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "", next_time_todos: typed } }
    assert_response :unprocessable_content
    assert_select ".toast[data-category='error']", text: /up to #{Ship::TODO_MAX} things for next time/
    assert_equal "submitted", @ship.reload.status
    assert_equal [], @ship.next_time_todos
  end

  test "the autosave keeps the next-time to-dos in the draft and the page puts them back" do
    sign_in_admin
    travel_to NOW do
      patch "/admin/ships/#{@ship.id}/draft", params: { outcome: "approve", approval_message: "Lovely!", next_time_todos: "- Use a release link" }
      assert_response :success
      get "/admin/ships/#{@ship.id}"
    end
    assert_equal "- Use a release link", @ship.reload.review_draft["next_time_todos"]
    assert_select "[data-review-checklist-draft-value*=?]", "Use a release link"
  end

  test "changes needed and reject never carry an approval message, even if one is sent" do
    sign_in_admin
    travel_to NOW do
      patch "/admin/ships/#{@ship.id}/request_changes", params: { reason_note: "- Fix the demo link", approval_message: "Lovely work!" }
    end
    assert_equal "changes_needed", @ship.reload.status
    assert_nil @ship.approval_message
  end

  test "approving twice (a double click) credits once" do
    sign_in_admin
    travel_to NOW do
      patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "" }
      patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "" }
      assert_redirected_to "/admin/ships/#{@ship.id}"
      follow_redirect!
    end
    assert_select ".toast[data-category='error']", text: /no longer waiting/
    assert_equal 2, CoinTransaction.where(user_id: @teen.id).count
    assert_equal 31, Coins::Balance.total(@teen)
  end

  test "approved hours can be lowered in steps but never raised, and bad values change nothing" do
    sign_in_admin
    [ "3.5", "0", "-1", "1.1", "lots" ].each do |text|
      travel_to NOW do
        patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: text }
        assert_response :unprocessable_content
        assert_select "input[name=approved_hours][value='#{text}']" if text == "lots" || text == "3.5"
      end
      assert_select ".toast[data-category='error']", minimum: 1
      assert_equal "submitted", @ship.reload.status, text
    end
    assert_equal 0, CoinTransaction.count

    travel_to(NOW) { patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "1.75" } }
    assert_equal "submitted", @ship.reload.status
    assert_select ".toast[data-category='error']", text: /why/
    travel_to(NOW) { patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "1.75", approved_hours_reason: "Idle time" } }
    assert_equal 6300, @ship.reload.approved_seconds
    assert_equal "Idle time", @ship.approved_hours_reason
  end

  test "approving while recent days are unsettled still credits and leaves a note on the ship" do
    sign_in_admin
    travel_to Time.utc(2026, 11, 9, 12) do
      patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "" }
      get "/admin/ships/#{@ship.id}"
    end
    @ship.reload
    assert_equal "approved", @ship.status
    assert_match(/2026-11-09/, @ship.payout_note)
    assert_equal 30, @ship.coin_breakdown[:base]
    assert_select ".hours-graph__note", text: /Payout note/
  end

  test "an unverified teen's coins are credited by approval" do
    assert @teen.verification_needs_submission?
    sign_in_admin
    travel_to(NOW) { patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "" } }
    assert_operator Coins::Balance.total(@teen), :>, 0
  end

  test "an admin cannot approve or reject their own ship: a friendly message, no forms, nothing changes" do
    make_admin(@teen)
    sign_in_as @teen

    get "/admin/ships/#{@ship.id}"
    assert_response :success
    assert_select ".admin-warning", /This is your own ship/
    assert_select "form[action$='/approve']", 0
    assert_select "form[action$='/reject']", 0

    patch "/admin/ships/#{@ship.id}/approve"
    assert_response :unprocessable_content
    assert_select ".toast", /You can't review your own ship/
    patch "/admin/ships/#{@ship.id}/reject", params: { reason_note: "Nope" }
    assert_response :unprocessable_content
    assert_select ".toast", /You can't review your own ship/

    assert_equal "submitted", @ship.reload.status
    assert_equal 0, CoinTransaction.count
  end

  test "approving a ship the teen withdrew changes nothing" do
    Ships::Withdraw.call(ship: @ship)
    sign_in_admin
    travel_to NOW do
      patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "" }
      follow_redirect!
    end
    assert_select ".toast[data-category='error']", text: /no longer waiting/
    assert_equal "withdrawn", @ship.reload.status
    assert_equal 0, CoinTransaction.count
  end

  test "rejecting with a preset and free text saves the reason, credits nothing and the teen can see it" do
    preset = Ships::Config.current.reject_reasons.first
    sign_in_admin
    patch "/admin/ships/#{@ship.id}/reject", params: { reason_preset: preset, reason_note: "Make it public please." }
    assert_redirected_to "/admin/ships"
    @ship.reload
    assert_equal "rejected", @ship.status
    assert_equal "#{preset}: Make it public please.", @ship.rejection_reason
    assert_equal @admin, @ship.reviewer
    assert_equal 0, CoinTransaction.count

    follow_redirect!
    assert_select ".toast[data-category='notice']", text: /rejected/
  end

  test "a rejection without a reason, or with one that is too long, is refused" do
    sign_in_admin
    patch "/admin/ships/#{@ship.id}/reject", params: { reason_preset: "", reason_note: "  " }
    assert_response :unprocessable_content
    assert_select ".toast[data-category='error']", text: /Give a reason/
    patch "/admin/ships/#{@ship.id}/reject", params: { reason_note: "x" * 1001 }
    assert_response :unprocessable_content
    assert_select ".toast[data-category='error']", text: /up to 1000 characters/
    assert_select "textarea[name=reason_note]", text: /\Ax{1001}\z/
    assert_equal "submitted", @ship.reload.status
  end

  test "an admin who deleted their account leaves the ship with no reviewer, and the page still renders" do
    sign_in_admin
    travel_to(NOW) { patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "" } }
    @admin.delete
    @ship.reload
    assert_nil @ship.reviewer_id
    make_admin(@teen) # any admin can read it
    sign_in_as @teen
    get "/admin/ships/#{@ship.id}"
    assert_select ".hours-graph__note", text: /a former reviewer/
  end

  test "decisions do not write names, emails or ship text to the request log" do
    sign_in_admin
    io = StringIO.new
    old = ActionController::Base.logger
    ActionController::Base.logger = ActiveSupport::Logger.new(io)
    begin
      travel_to(NOW) { patch "/admin/ships/#{@ship.id}/approve", params: { approved_hours: "" } }
      second_ship.then { |ship| patch "/admin/ships/#{ship.id}/reject", params: { reason_note: "UNIQUE-REASON-789" } }
    ensure
      ActionController::Base.logger = old
    end
    assert_includes io.string, "Parameters:"
    assert_not_includes io.string, "UNIQUE-REASON-789"
    assert_not_includes io.string, "Casey Teen"
    assert_not_includes io.string, "casey@example.com"
  end
end
