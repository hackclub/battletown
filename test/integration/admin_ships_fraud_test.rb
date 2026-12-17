require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"
require_relative "../support/fraudy_helper"

# Fraudy's check on the review page: the two endpoints, the placeholder under the Hackatime check, and the check starting at submit. Every case runs with the
# flag on and with it off.
class AdminShipsFraudTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include AdminSignIn
  include ShipsTestSupport
  include FraudyHelper

  setup do
    @teen = connect_hackatime(users(:new_user))
    @teen.update_columns(display_name: "Casey Teen", created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    (7..9).each { |day| code(@teen, Date.new(2026, 11, day), HOUR) }
    @project = make_project(@teen)
    @ship = nil
    clear_enqueued_jobs
  end

  # Made with the flag off, so the check has not started yet: each case starts it (or not) itself.
  def ship = @ship ||= without_feature(:fraud_check) { submit_ship(@project) }

  test "with the flag on a waiting ship starts its check when the endpoint is read, and the rows come back as JSON" do
    with_feature(:fraud_check) do
      as_admin
      assert_enqueued_jobs 1, only: FraudCheckJob do
        get fraud_admin_ship_path(ship), as: :json
      end
      assert_response :success
      body = response.parsed_body
      assert_equal true, body["enabled"]
      assert_equal true, body["pending"]
      assert_equal [ { "project" => "space-farm", "url" => "https://fraudy.hackclub.com/?u=4321&project=space-farm", "state" => "pending" } ], body["checks"]

      Ships::FraudCheck.run(ship, client: FakeClient.new(scored), lookup: ->(_) { nil })
      get fraud_admin_ship_path(ship), as: :json
      row = response.parsed_body["checks"].first
      assert_equal false, response.parsed_body["pending"]
      assert_equal [ "scored", "suspicious", "Suspicious", "warning", "10 h", "3 h", "8.67 h" ], row.values_at("state", "prediction", "label", "variant", "human_text", "ai_text", "total_text")
      assert_equal [ "10h", "3h", "8.67h" ], row.values_at("human_short", "ai_short", "total_short")
      assert_not_includes response.body, FraudyHelper::TOKEN
    end
  end

  test "a ship that is not waiting is only read, never started" do
    with_feature(:fraud_check) do
      ship.update_columns(status: "rejected", rejection_reason: "x", reviewed_at: Time.current)
      as_admin
      assert_no_enqueued_jobs do
        get fraud_admin_ship_path(ship), as: :json
      end
      assert_equal %w[none], response.parsed_body["checks"].map { |row| row["state"] }
      assert_equal false, response.parsed_body["pending"]
    end
  end

  test "with the flag off, or with no token, the endpoints say disabled and nothing is cached, enqueued or audited" do
    as_admin
    ship
    refused = lambda do
      get fraud_admin_ship_path(ship), as: :json
      assert_response :success
      assert_equal({ "enabled" => false, "checks" => [], "pending" => false }, response.parsed_body)
      post recheck_fraud_admin_ship_path(ship), as: :json
      assert_equal({ "enabled" => false, "checks" => [], "pending" => false }, response.parsed_body)
    end
    without_feature(:fraud_check, &refused)
    with_feature(:fraud_check) { ENV.delete("FRAUDY_TOKEN"); refused.call }
    assert_no_enqueued_jobs
    assert_equal 0, AdminAuditEvent.where(action: "ship_fraud_rechecked").count
    assert_equal %w[none], Ships::FraudCheck.status(ship).map { |row| row[:state] }
  end

  test "Check again asks afresh for every project, answers with the pending rows and writes one audit row naming only the count" do
    with_feature(:fraud_check) do
      as_admin
      Ships::FraudCheck.request(ship)
      Ships::FraudCheck.run(ship, client: FakeClient.new(scored), lookup: ->(_) { nil })
      clear_enqueued_jobs
      assert_enqueued_jobs 1, only: FraudCheckJob do
        post recheck_fraud_admin_ship_path(ship), as: :json
      end
      assert_response :success
      assert_equal %w[pending], response.parsed_body["checks"].map { |row| row["state"] }
      assert_equal true, response.parsed_body["pending"]
      event = AdminAuditEvent.find_by!(action: "ship_fraud_rechecked")
      assert_equal({ "ship_id" => ship.id, "projects" => 1 }, event.metadata)
      assert_not_includes event.metadata.to_json, FraudyHelper::TOKEN
    end
  end

  test "a ship whose code is not on GitHub shows no_repo and starts nothing" do
    with_feature(:fraud_check) do
      ship.update_columns(repo_url: "https://gitlab.com/octo/space-farm")
      as_admin
      assert_no_enqueued_jobs { get fraud_admin_ship_path(ship), as: :json }
      assert_equal [ "no_repo" ], response.parsed_body["checks"].map { |row| row["state"] }
      assert_equal false, response.parsed_body["pending"]
    end
  end

  test "the endpoints are for staff only" do
    with_feature(:fraud_check) do
      ship
      sign_in_as @teen
      get fraud_admin_ship_path(ship), as: :json
      assert_response :not_found
      post recheck_fraud_admin_ship_path(ship), as: :json
      assert_response :not_found
    end
  end

  test "the review page carries the placeholder under the Hackatime check only with the flag on" do
    ship
    as_admin
    with_feature(:fraud_check) do
      get admin_ship_path(ship)
      assert_response :success
      assert_select "[data-review-checklist-fraud-url-value=?]", fraud_admin_ship_path(ship)
      assert_select "li[data-key=hackatime] [data-evidence=fraud]", 1
      assert_select "[data-evidence=fraud]", text: /Checking with Fraudy/
      # The project's pill holds the figure slots (hidden, with the app's own icons) the page fills once Fraudy has scored it, and the key to them sits hidden in the box.
      assert_select "li[data-key=hackatime] a.badge.chip-name[data-fraud-project=space-farm]", 1
      assert_select "a[data-fraud-project] .fraud-fig[hidden][data-fraud-slot]", 4
      assert_select "a[data-fraud-project] [data-fraud-slot=human] svg.icon--person", 1
      assert_select "a[data-fraud-project] [data-fraud-slot=ai] svg.icon--robot", 1
      assert_select "a[data-fraud-project] [data-fraud-slot=total] svg.icon--warning", 1
      assert_select "a[data-fraud-project] [data-fraud-slot=checking] svg.icon--clock", 1
      assert_select "a[data-fraud-project][href]", 0
      assert_select "[data-evidence=fraud] p[hidden][data-fraud-key] svg", 3
    end
    without_feature(:fraud_check) do
      get admin_ship_path(ship)
      assert_response :success
      assert_no_match(/fraud/i, response.body)
      assert_select "li[data-key=hackatime] span.badge.chip-name", 1
      assert_select "[data-fraud-project]", 0
    end
    with_feature(:fraud_check) do
      ENV.delete("FRAUDY_TOKEN")
      get admin_ship_path(ship)
      assert_no_match(/fraud/i, response.body)
    end
  end

  test "submitting a ship starts the check with the flag on, and does nothing with it off" do
    with_feature(:fraud_check) do
      assert_enqueued_jobs 1, only: FraudCheckJob do
        submit_ship(@project)
      end
      assert_equal %w[pending], Ships::FraudCheck.status(Ship.order(:id).last).map { |row| row[:state] }
    end
  end

  test "with the flag off a submission enqueues nothing and caches nothing" do
    without_feature(:fraud_check) do
      assert_no_enqueued_jobs do
        submit_ship(@project)
      end
      assert_equal %w[none], Ships::FraudCheck.status(Ship.order(:id).last).map { |row| row[:state] }
    end
  end

  test "a failure in the check cannot fail the submission" do
    with_feature(:fraud_check) do
      stub_method(FraudCheckJob, :perform_later, ->(*) { raise "queue down" }) do
        assert_equal "submitted", submit_ship(@project).status
      end
    end
  end

  test "a draft saved without submitting starts no check" do
    with_feature(:fraud_check) do
      assert_no_enqueued_jobs { submit_ship(@project, submit: false) }
    end
  end
end
