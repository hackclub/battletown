require "test_helper"
require_relative "../support/ships_test_support"

# The per-recording paint: PATCH /admin/ships/:id/reviewer_lapse_split saves what the reviewer painted and watched on one recording and rewrites the ship's
# Lapse totals; POST .../lapse_afk stores the idle stretches automatic detection found.
class AdminLapseSplitTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include ActiveJob::TestHelper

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

  def paint(id, length, segments, seen = [ [ 0, length ] ])
    patch(reviewer_lapse_split_admin_ship_path(@ship), params: { timelapse_id: id, length_seconds: length, segments: segments.to_json, seen: seen.to_json })
  end

  def rows = ShipLapseSplit.where(ship: @ship)

  test "saves the paint and what was watched, answers with the ship's totals and whether the recording is complete, and the limits read the totals" do
    paint("t1", H, [ [ 0, 1800, "art" ], [ 1800, 2700, "code" ], [ 2700, 3600, "off" ] ])

    assert_response :success
    body = response.parsed_body
    assert_in_delta 0.25, body["lapse_cut"], 0.001
    assert_in_delta 0.25, body["lapse_coding"], 0.001
    assert_equal true, body["complete"]
    row = rows.sole
    assert_equal [ "t1", H, [ [ 0, 1800, "art" ], [ 1800, 2700, "code" ], [ 2700, 3600, "off" ] ], [ [ 0, H ] ] ], [ row.timelapse_id, row.length_seconds, row.segments, row.seen ]
    assert_equal [ 1.75, 0.25 ], [ @ship.reload.reviewer_lapse_hours.to_f, @ship.reviewer_lapse_coding_hours.to_f ]
    limits = Ships::Limits.for(@ship)
    assert_equal [ 0.25 * H, 0.25 * H ], [ limits.lapse_cut.to_f, limits.lapse_coding.to_f ]
  end

  test "a recording not watched to the end, or not fully painted, is not complete" do
    paint("t1", H, [ [ 0, H, "art" ] ], [ [ 0, 1800 ] ])
    assert_equal false, response.parsed_body["complete"]

    paint("t1", H, [ [ 0, 1800, "art" ] ])
    assert_equal false, response.parsed_body["complete"]
    assert_equal [ [ 0, 1800, "art" ] ], rows.sole.segments
  end

  test "the ship's totals are the sum of the recordings" do
    paint("t1", H, [ [ 0, 1800, "off" ] ])
    paint("t2", H, [ [ 0, 900, "code" ], [ 900, 1800, "off" ] ])

    assert_in_delta 0.75, response.parsed_body["lapse_cut"], 0.001
    assert_in_delta 0.25, response.parsed_body["lapse_coding"], 0.001
    assert_equal 2, rows.count

    paint("t1", H, [ [ 0, H, "art" ] ])
    assert_in_delta 0.25, response.parsed_body["lapse_cut"], 0.001
  end

  def ask_afk
    post lapse_afk_admin_ship_path(@ship), params: { timelapse_id: "t1", length_seconds: H }.to_json, headers: { "Content-Type" => "application/json" }
  end

  test "the first ask for AFK detection starts the job and answers pending, the next ask after it ran has the stretches" do
    stub_method(Lapse, :playback_url, ->(*) { "https://cdn.example/t1.mp4" }) do
      stub_method(Lapse::Afk, :intervals, ->(*) { [ [ 600, 1800 ] ] }) do
        assert_enqueued_with(job: LapseAfkJob, args: [ @ship.id, "t1", H ]) { ask_afk }
        assert_response :success
        assert_equal({ "available" => true, "pending" => true }, response.parsed_body)
        assert_equal 0, rows.count

        perform_enqueued_jobs
      end
    end
    assert_equal [ [ 600, 1800 ] ], rows.sole.afk

    ask_afk
    assert_equal true, response.parsed_body["available"]
    assert_nil response.parsed_body["pending"]
    assert_equal [ [ 600, 1800 ] ], response.parsed_body["afk"]
    assert_in_delta 1200 / 3600.0, response.parsed_body["lapse_cut"], 0.001

    paint("t1", H, [ [ 0, 600, "art" ], [ 1800, H, "art" ] ])
    assert_in_delta 1200 / 3600.0, response.parsed_body["lapse_cut"], 0.001
    assert_equal [ [ 600, 1800 ] ], rows.sole.afk
    assert_equal true, response.parsed_body["complete"], "idle time counts as painted"

    paint("t1", H, [ [ 0, 1500, "art" ], [ 1500, H, "code" ] ])
    assert_in_delta 0, response.parsed_body["lapse_cut"], 0.001, "the reviewer's paint over an idle stretch wins"
  end

  test "a recording with no idle stretch is stored as checked with none" do
    stub_method(Lapse, :playback_url, ->(*) { "https://cdn.example/t1.mp4" }) do
      stub_method(Lapse::Afk, :intervals, ->(*) { [] }) do
        ask_afk
        perform_enqueued_jobs
      end
    end
    assert_equal [], rows.sole.afk
    ask_afk
    assert_equal [], response.parsed_body["afk"]
  end

  test "says AFK detection is not available when there is no video, and the job leaves a marker so the page stops asking" do
    memory = ActiveSupport::Cache::MemoryStore.new
    stub_method(Rails, :cache, ->(*) { memory }) do
      stub_method(Lapse, :playback_url, ->(*) { nil }) do
        ask_afk
        assert_equal true, response.parsed_body["pending"]
        perform_enqueued_jobs
        ask_afk
      end
    end
    assert_equal false, response.parsed_body["available"]
    assert_equal 0, rows.count
  end

  test "refuses an odd recording id and a ship no longer in review" do
    paint("../x", H, [])
    assert_response :unprocessable_content

    @ship.update_columns(status: "approved", approved_seconds: H, reviewed_at: Time.utc(2026, 11, 21))
    paint("t1", H, [ [ 0, H, "off" ] ])
    assert_response :unprocessable_content
    assert_equal 0, rows.count
  end

  test "bad JSON is read as no paint" do
    patch reviewer_lapse_split_admin_ship_path(@ship), params: { timelapse_id: "t1", length_seconds: H, segments: "{oops", seen: "nope" }
    assert_response :success
    assert_empty rows.sole.segments
  end
end
