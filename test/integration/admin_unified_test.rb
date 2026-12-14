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
    end
    assert_equal 0, AdminAuditEvent.count
    assert_equal %w[failed needs_review], [ failed, doubtful ].map { |ship| UnifiedAirtablePush.find_by!(ship: ship).status }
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
    assert_select ".admin-nps__panel .badge.badge--muted", text: "Submit box: ticked when the row is created"
    assert_select "#unified-not-configured", text: /Still blank: base_id, table_id, code_url/
    assert_select ".admin-stat__item", text: /Waiting for the player to sign in\s*1/
    assert_select "#unified-awaiting", text: /no birthday in Hack Club Auth: 1/
    assert_select ".admin-stat__item", text: /Waiting\s*1/
    assert_select ".admin-stat__item", text: /Pushed\s*1/
    assert_select ".admin-stat__item", text: /Failed\s*1/
    assert_select ".admin-stat__item", text: /Needs a person to look\s*1/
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
    assert_select ".admin-nps__halt", text: /not set up yet/, message: "the base comes first"
    with_unified_flag { get admin_unified_path } # the test's configured base
    assert_select ".admin-nps__halt", text: /no token/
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

  test "the dashboard links to the page without reading the outbox" do
    sign_in_admin
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get admin_root_path }

    assert_select "nav.admin-nav a[href=?]", admin_unified_path, text: "Unified push"
    assert_empty queries.grep(/unified_airtable_pushes/)
  end
end
