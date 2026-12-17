require "test_helper"
require_relative "../support/unified_airtable_helper"

# /admin/unified: the push of approved ships to the Unified YSWS Projects DB, for staff only. Counts and ids, never a person, an email, a URL, a
# description or the token; two audited buttons that change Battletown's outbox only; nothing on the page talks to Airtable.
class AdminUnifiedTest < ActionDispatch::IntegrationTest
  include UnifiedAirtableHelper

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @admin = users(:onboarded)
    @teen = users(:new_user)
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

  def sign_in_admin
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    sign_in_as @admin
  end

  test "signed-out visitors and non-admins get a 404 on every route of the page, and nothing is changed or logged" do
    doubtful = approved_ship(status: "needs_review", last_error_code: "exhausted")
    failed = approved_ship(status: "failed", last_error_code: "exhausted")
    held = approved_ship(repo: "https://github.com/octo/held-1", status: "needs_review", last_error_code: "possible_double_claim")
    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    [ nil, @admin, @teen ].each do |visitor|
      delete logout_path if visitor
      sign_in_as(visitor) if visitor
      get admin_unified_path
      assert_response :not_found
      post admin_unified_retry_path
      assert_response :not_found
      post admin_unified_resolve_path(id: UnifiedAirtablePush.find_by!(ship: doubtful).id, outcome: "pushed")
      assert_response :not_found
      post admin_unified_send_with_reason_path, params: { id: UnifiedAirtablePush.find_by!(ship: held).id, reason: "Checked by hand" }
      assert_response :not_found
    end
    assert_equal({}, held.reload.approval_overrides)
    assert_equal 0, AdminAuditEvent.count
    assert_equal %w[failed needs_review needs_review], [ failed, doubtful, held ].map { |ship| UnifiedAirtablePush.find_by!(ship: ship).status }
  end

  test "the page shows the switch, the token, the base not set up (with the blank ids), the counts and the never-filled fields, with no person, URL, text or token" do
    user = unified_player(email: "octo@example.com")
    approved_ship(user, description: "SECRETDESCRIPTION")
    approved_ship(user, repo: "https://github.com/octo/game-3", status: "awaiting_signin", awaiting_since: NOW, last_error_code: "missing_birthday")
    approved_ship(user, repo: "https://github.com/octo/moon-base", status: "pushed", pushed_at: 5.minutes.ago, airtable_record_id: "rec00000000000077")
    refused = approved_ship(user, repo: "https://github.com/octo/game-1", status: "failed", attempts: 2, last_error_code: "exhausted")
    unsure = approved_ship(user, repo: "https://github.com/octo/game-2", status: "needs_review", attempts: 8, last_error_code: "ambiguous_no_lookup")
    sign_in_admin

    with_submission_config(blank_submission_config) { get admin_unified_path }

    assert_response :success
    assert_select ".admin-nps__panel .badge", text: "Push switch (unified_airtable): off"
    assert_select ".admin-nps__panel .badge", text: "Token: yes"
    assert_select ".admin-nps__panel .badge", text: "Submission base: not set up"
    assert_select ".admin-nps__panel .badge", text: "Incomplete rows: never sent"
    assert_select ".admin-nps__panel .badge[data-variant=muted]", text: "Submit box: ticked when the row is created"
    assert_select "#unified-not-configured", text: /Still blank: base_id, table_id, code_url/
    assert_select "[data-variant=admin-stat]", text: /Waiting for the player to sign in\s*1/
    assert_select "#unified-awaiting", text: /no birthday in Hack Club Auth: 1/
    assert_select "[data-variant=admin-stat]", text: /Waiting\s*1/
    assert_select "[data-variant=admin-stat]", text: /Pushed\s*1/
    assert_select "[data-variant=admin-stat]", text: /Failed\s*1/
    assert_select "[data-variant=admin-stat]", text: /Needs a person to look\s*1/
    assert_select "th[scope=row]", text: "##{UnifiedAirtablePush.find_by!(ship: refused).id}"
    assert_select "a[href=?]", admin_ship_path(unsure.id)
    assert_select "#unified-never-filled", text: /GitHub Username \(Hack Club Auth has no GitHub username/
    assert_select "form[action=?] button", admin_unified_retry_path, text: "Retry failed ships"
    assert_select "#unified-review-codes", text: /ambiguous_no_lookup: 1/
    assert_select "form[action=?] button", admin_unified_resolve_path(id: UnifiedAirtablePush.find_by!(ship: unsure).id, outcome: "missing"), text: "Try again"
    assert_match(/is first looked up by its Ship ID, and created only if/, response.body)
    [ "octo@example.com", "SECRETDESCRIPTION", "github.com/octo", "Player Example", "U0SECRETSLACK", FakeAirtable::TOKEN, FakeHca::ACCESS_TOKEN,
      "pat.example@example.com", "Home Example Street", "2010-05-04" ].each do |secret|
      assert_not_includes response.body, secret, secret
    end
    assert_empty @fake.requests + @unified.requests, "the page never talks to Airtable"
    assert_empty @hca.requests_for("GET", "/api/v1/me"), "nor to Hack Club Auth"
  end

  test "with the flag on the switch says so, and a halt is explained" do
    approved_ship
    sign_in_admin
    ENV.delete("AIRTABLE_TOKEN")

    with_submission_config(blank_submission_config) { with_unified_flag { get admin_unified_path } }

    assert_select ".admin-nps__panel .badge", text: "Push switch (unified_airtable): on"
    assert_select ".admin-nps__panel .badge", text: "Token: no"
    assert_select ".alert[data-variant~=boxed]", text: /not set up yet/, message: "the base comes first"
    with_unified_flag { get admin_unified_path } # the test's configured base
    assert_select ".alert[data-variant~=boxed]", text: /no token/
    assert_select "#unified-not-configured", count: 0
  end

  test "retry puts refused ships back in the queue and writes the audit row first; it never talks to Airtable" do
    approved_ship(status: "failed", attempts: 2, last_error_code: "exhausted")
    approved_ship(repo: "https://github.com/octo/game-1", status: "failed", attempts: 1, last_error_code: "exhausted")
    approved_ship(repo: "https://github.com/octo/game-2", status: "pushed", pushed_at: 1.minute.ago)
    sign_in_admin

    assert_difference -> { AdminAuditEvent.where(action: "unified_airtable_retry").count }, 1 do
      post admin_unified_retry_path
    end

    assert_redirected_to admin_unified_path
    event = AdminAuditEvent.where(action: "unified_airtable_retry").sole
    assert_equal [ @admin.id, { "failed" => 2 } ], [ event.actor_id, event.metadata ]
    assert_equal({ "pending" => 2, "pushed" => 1 }, UnifiedAirtablePush.group(:status).count)
    assert_empty @fake.requests
  end

  test "a person settles a doubtful row either way, audited with the outcome; anything else is a 404 and changes nothing" do
    found = UnifiedAirtablePush.find_by!(ship: approved_ship(status: "needs_review", last_error_code: "exhausted"))
    lost = UnifiedAirtablePush.find_by!(ship: approved_ship(repo: "https://github.com/octo/game-1", status: "needs_review", last_error_code: "exhausted"))
    waiting = UnifiedAirtablePush.find_by!(ship: approved_ship(repo: "https://github.com/octo/game-2"))
    sign_in_admin

    post admin_unified_resolve_path(id: found.id, outcome: "pushed")
    post admin_unified_resolve_path(id: lost.id, outcome: "missing")

    assert_equal [ "pushed", "pending" ], [ found.reload.status, lost.reload.status ]
    events = AdminAuditEvent.where(action: "unified_airtable_resolve").order(:id)
    assert_equal [ [ "UnifiedAirtablePush", found.id, { "outcome" => "pushed" } ], [ "UnifiedAirtablePush", lost.id, { "outcome" => "missing" } ] ],
                 events.map { |event| [ event.subject_type, event.subject_id, event.metadata ] }

    [ [ waiting.id, "pushed" ], [ found.id, "missing" ], [ lost.id, "deleted" ] ].each do |id, outcome|
      assert_no_difference -> { AdminAuditEvent.count } do
        post admin_unified_resolve_path(id: id, outcome: outcome)
      end
      assert_response :not_found
    end
    assert_equal "pending", waiting.reload.status
    assert_empty @fake.requests
  end

  test "a row held as possible_double_claim shows a reason form; other held rows do not" do
    approved_ship(status: "needs_review", last_error_code: "exhausted")
    held = UnifiedAirtablePush.find_by!(ship: approved_ship(repo: "https://github.com/octo/held-1", status: "needs_review", last_error_code: "possible_double_claim"))
    sign_in_admin

    get admin_unified_path

    assert_select "form[action=?]", admin_unified_send_with_reason_path, count: 1
    assert_select "form[action=?] input[name=id][value=?]", admin_unified_send_with_reason_path, held.id.to_s
    assert_select "form[action=?] input[name=reason][required][maxlength=?]", admin_unified_send_with_reason_path, Ships::ApprovalBlockers::REASON_MAX.to_s
    assert_select "form[action=?] label", admin_unified_send_with_reason_path, text: "Reason to send anyway"
    assert_select "form[action=?] input[type=submit][value=?]", admin_unified_send_with_reason_path, "Send with this reason"
  end

  test "sending a held row with a reason keeps it as the ship's double_claim reason, audits it like an approval reason, and puts the row back in the queue" do
    ship = approved_ship(status: "needs_review", last_error_code: "possible_double_claim")
    ship.update_columns(approval_overrides: { "duplicate" => "Same team" })
    push = UnifiedAirtablePush.find_by!(ship: ship)
    sign_in_admin

    assert_difference -> { AdminAuditEvent.where(action: "ship_approval_overridden").count }, 1 do
      post admin_unified_send_with_reason_path, params: { id: push.id, reason: "  Scraps paid the art;\n this ship is the code  " }
    end

    assert_redirected_to admin_unified_path
    assert_equal "Queued to be sent with your reason.", flash[:notice]
    assert_equal({ "duplicate" => "Same team", "double_claim" => "Scraps paid the art; this ship is the code" }, ship.reload.approval_overrides)
    assert_equal [ "pending", nil ], [ push.reload.status, push.last_error_code ]
    event = AdminAuditEvent.where(action: "ship_approval_overridden").sole
    assert_equal [ "Ship", ship.id, @admin.id,
                   { "reason_duplicate" => "Same team", "reason_double_claim" => "Scraps paid the art; this ship is the code", "ship_id" => ship.id } ],
                 [ event.subject_type, event.subject_id, event.actor_id, event.metadata ]
    assert_empty @fake.requests + @unified.requests, "the page never talks to Airtable"
  end

  test "the next push run sends the row with the facts and the reviewer's reason, and without the automatic not-claimed-again sentence" do
    other = @unified.seed({ LOOKUP[:code_url] => "https://github.com/someone/elsewhere", LOOKUP[:playable_url] => "https://octo.example.org/space-farm/", LOOKUP[:program] => [ "recSCRAPSV20000000" ],
                            LOOKUP[:program_name] => "Scraps v2", LOOKUP[:approved_at] => "2026-11-25", LOOKUP[:hours] => 5.3, LOOKUP[:email] => "pat.example@example.com" })
    ship = approved_ship
    assert_equal [ 1, 0 ], with_unified_flag { unified_run }.values_at(:needs_review, :pushed), "held without a reason"
    sign_in_admin

    travel_to(NOW) { post admin_unified_send_with_reason_path, params: { id: UnifiedAirtablePush.find_by!(ship: ship).id, reason: "Scraps v2 paid only the art; this ship is the code" } }

    assert_equal 1, with_unified_flag { unified_run }[:pushed]
    text = @fake.rows.sole[:fields][FIELD[:duplicate_justification]]
    assert_includes text, "Reviewer's reason for approving: Scraps v2 paid only the art; this ship is the code."
    assert_not_includes text, "not claimed again"
    assert_not_includes text, other
  end

  test "a blank or over-long reason, a row held for another reason, a pending row, or a missing row changes nothing and is refused plainly" do
    held = UnifiedAirtablePush.find_by!(ship: approved_ship(status: "needs_review", last_error_code: "possible_double_claim"))
    other = UnifiedAirtablePush.find_by!(ship: approved_ship(repo: "https://github.com/octo/other-1", status: "needs_review", last_error_code: "exhausted"))
    waiting = UnifiedAirtablePush.find_by!(ship: approved_ship(repo: "https://github.com/octo/other-2"))
    sign_in_admin

    [ "", "   ", "x" * (Ships::ApprovalBlockers::REASON_MAX + 1) ].each do |reason|
      assert_no_difference -> { AdminAuditEvent.count } do
        post admin_unified_send_with_reason_path, params: { id: held.id, reason: reason }
      end
      assert_redirected_to admin_unified_path
      assert_match(/\AType a reason|\AThe reason can be at most 200/, flash[:alert])
    end
    [ other.id, waiting.id, 0 ].each do |id|
      assert_no_difference -> { AdminAuditEvent.count } do
        post admin_unified_send_with_reason_path, params: { id: id, reason: "Checked by hand" }
      end
      assert_response :not_found
    end
    assert_equal "needs_review", held.reload.status
    assert_equal [ {}, {}, {} ], [ held, other, waiting ].map { |push| push.ship.reload.approval_overrides }
    assert_equal [ "needs_review", "exhausted" ], [ other.reload.status, other.last_error_code ]
  end

  test "the dashboard links to the page without reading the outbox" do
    sign_in_admin
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get admin_root_path }

    assert_select "nav.admin-nav a[href=?]", admin_unified_path, text: "Unified push"
    assert_empty queries.grep(/unified_airtable_pushes/)
  end
end
