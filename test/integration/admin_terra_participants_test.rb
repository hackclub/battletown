require "test_helper"
require_relative "../support/admin_sign_in"

# /admin/terra: staff paste Terra's list of participants (and only there), look an email up, and see the counts.
class AdminTerraParticipantsTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ActiveJob::TestHelper

  setup { as_admin }

  test "pasting a list adds it, flashes the counts, audits counts only and queues the scan" do
    assert_enqueued_with(job: YswsMilestoneScanJob) do
      post "/admin/terra/participants", params: { list_emails: "Email\na@example.com\nB@example.com\nnonsense\n", mode: "add" }
    end
    assert_redirected_to "/admin/terra"
    assert_equal [ "a@example.com", "b@example.com" ].map { |email| YswsParticipant.digest(email) }.sort, YswsParticipant.order(:email_digest).pluck(:email_digest)
    follow_redirect!
    assert_select ".alert, [role=status], .flash", text: /Added 2, already there 0, skipped 1 invalid/
    assert_select "#participants-status", text: /2 emails on the list/

    event = AdminAuditEvent.where(action: "ysws_participants_loaded").sole
    assert_equal({ "program" => "terra", "mode" => "add", "added" => 2, "existing" => 0, "skipped" => 1, "removed" => 0 }, event.metadata)
    assert_no_match(/example\.com|a@|b@/, event.to_json)
    assert_no_match(/example\.com/, flash[:notice].to_s)
    assert_no_match(/example\.com/, response.body)
  end

  test "Add to list repeats cleanly and Replace list replaces" do
    post "/admin/terra/participants", params: { list_emails: "a@example.com\nb@example.com", mode: "add" }
    post "/admin/terra/participants", params: { list_emails: "b@example.com\nc@example.com", mode: "add" }
    assert_equal 3, YswsParticipant.count
    post "/admin/terra/participants", params: { list_emails: "c@example.com", mode: "replace" }
    assert_equal [ YswsParticipant.digest("c@example.com") ], YswsParticipant.pluck(:email_digest)
    assert_equal "replace", AdminAuditEvent.where(action: "ysws_participants_loaded").order(:id).last.metadata["mode"]
  end

  test "an empty or invalid paste changes nothing and says so" do
    YswsParticipant.create!(ysws: "terra", email_digest: YswsParticipant.digest("a@example.com"))
    post "/admin/terra/participants", params: { list_emails: "", mode: "replace" }
    assert_redirected_to "/admin/terra"
    assert_equal 1, YswsParticipant.count
    assert_empty AdminAuditEvent.where(action: "ysws_participants_loaded")
  end

  test "the lookup says yes or no and the page never lists the emails" do
    YswsParticipant.create!(ysws: "terra", email_digest: YswsParticipant.digest("mira@example.com"))
    get "/admin/terra", params: { check_email: " MIRA@example.com " }
    assert_select "#participants-check", text: /Yes/
    assert_no_match(/mira@example\.com/, response.body)
    get "/admin/terra", params: { check_email: "nobody@example.com" }
    assert_select "#participants-check", text: /No/
  end

  test "the page shows the count of milestone bonuses paid" do
    Coins::Ledger.credit(user: users(:new_user), amount: 15, kind: "ysws_milestone", idempotency_key: "ysws_milestone:terra:#{users(:new_user).id}")
    get "/admin/terra"
    assert_select "#participants-status", text: /1 milestone bonus paid/
  end

  test "Crescent's page has no list and its route does not exist" do
    get "/admin/crescent"
    assert_response :success
    assert_select "#participants-status", 0
    assert_select "textarea", 0
    post "/admin/crescent/participants", params: { list_emails: "a@example.com" }
    assert_response :not_found
    assert_equal 0, YswsParticipant.count
  end

  test "pasted emails are filtered out of the request log" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    assert_equal({ "list_emails" => "[FILTERED]", "check_email" => "[FILTERED]", "mode" => "add" }, filter.filter("list_emails" => "a@example.com", "check_email" => "a@example.com", "mode" => "add"))
  end
end
