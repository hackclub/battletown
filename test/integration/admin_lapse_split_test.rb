require "test_helper"
require_relative "../support/ships_test_support"

# The per-recording Lapse split: PATCH /admin/ships/:id/reviewer_lapse_split saves one recording's art / coding / not working and rewrites the ship's totals.
class AdminLapseSplitTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  H = 3600

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @amy = users(:onboarded)
    ENV["ADMIN_HCA_UIDS"] = @amy.hca_uid
    owner = User.create!(hca_uid: "ident!lapse-split-teen", display_name: "Teen")
    project = Project.create!(user: owner, name: "Rocket", kind: "game")
    insert_ship_sql!(raw_ship_values(owner, project, status: "submitted", coded_seconds: 10 * H, submitted_at: Time.utc(2026, 11, 20)))
    @ship = Ship.where(project_id: project.id).sole
    @ship.update_columns(lapse_seconds: 2 * H, art_seconds: 4 * H, ai_coding_seconds: 0, daily_seconds: { @ship.window_start_date.to_s => 10 * H })
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @amy.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def split(id, duration, art, coding) = patch(reviewer_lapse_split_admin_ship_path(@ship), params: { timelapse_id: id, duration_seconds: duration, art_seconds: art, coding_seconds: coding })

  test "saves a recording's split and answers with the ship's totals, which the limits read" do
    split("t1", H, H / 2, H / 4)

    assert_response :success
    body = response.parsed_body
    assert_in_delta 0.25, body["lapse_cut"], 0.001
    assert_in_delta 0.25, body["lapse_coding"], 0.001
    row = @ship.lapse_splits.sole
    assert_equal [ "t1", H, H / 2, H / 4, H / 4 ], [ row.timelapse_id, row.duration_seconds, row.art_seconds, row.coding_seconds, row.not_working_seconds ]
    assert_equal [ 1.75, 0.25 ], [ @ship.reload.reviewer_lapse_hours.to_f, @ship.reviewer_lapse_coding_hours.to_f ]
    limits = Ships::Limits.for(@ship)
    assert_equal [ 0.25 * H, 0.25 * H ], [ limits.lapse_cut.to_f, limits.lapse_coding.to_f ]
  end

  test "the ship's totals are the sum of the recordings, and a recording put back to all art takes its part back" do
    split("t1", H, H / 2, 0)
    split("t2", H, H, 0).then { assert_equal 1, @ship.lapse_splits.count }
    split("t3", H / 2, 0, H / 2)
    assert_in_delta 0.5, response.parsed_body["lapse_cut"], 0.001
    assert_in_delta 0.5, response.parsed_body["lapse_coding"], 0.001

    split("t1", H, H, 0)
    assert_equal [ "t3" ], @ship.lapse_splits.pluck(:timelapse_id)
    assert_in_delta 0, response.parsed_body["lapse_cut"], 0.001
    assert_in_delta 0.5, response.parsed_body["lapse_coding"], 0.001

    split("t3", H / 2, H / 2, 0)
    assert_equal 0, @ship.lapse_splits.count
    assert_nil @ship.reload.reviewer_lapse_hours
    assert_nil @ship.reviewer_lapse_coding_hours
  end

  test "a split never exceeds its recording or the ship's recorded Lapse time" do
    split("t1", 5 * H, 10 * H, 10 * H)
    assert_equal 0, ShipLapseSplit.where(ship: @ship).count
    split("t1", 5 * H, 0, 10 * H)
    assert_response :success, response.body
    row = ShipLapseSplit.where(ship: @ship).sole
    assert_equal [ 2 * H, 0, 2 * H ], [ row.duration_seconds, row.art_seconds, row.coding_seconds ]
  end

  test "refuses an odd recording id, the ship's own player, and a ship no longer in review" do
    split("../x", H, 0, 0)
    assert_response :unprocessable_content

    @ship.update_columns(status: "approved", approved_seconds: H, reviewed_at: Time.utc(2026, 11, 21))
    split("t1", H, 0, 0)
    assert_response :unprocessable_content
    assert_equal 0, @ship.lapse_splits.count
  end
end
