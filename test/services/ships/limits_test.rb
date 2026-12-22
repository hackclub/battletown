require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"

class Ships::LimitsTest < ActiveSupport::TestCase
  include CoinsHelper
  include ShipsTestSupport

  H = 3600

  test "ai coding counts at a third (Savepoint's worked example)" do
    limits = Ships::Limits.new(coded_seconds: 10 * H, ai_coding_seconds: 3 * H)
    assert_equal 8 * H, limits.most
    assert_equal 2 * H, limits.ai_cut
    assert_equal "Hackatime has 3 h of AI coding on this project, which counts at a third (1 h).", limits.reason
  end

  test "art counts at most 30% of the approved hours (Savepoint's worked example: claimed 10, ai 3, art 4 gives 5.71)" do
    limits = Ships::Limits.new(coded_seconds: 10 * H, ai_coding_seconds: 3 * H, art_seconds: 4 * H, lapse_seconds: H)
    assert_equal 4 * H, limits.coding_cap
    assert_in_delta 1.71 * H, limits.art_allowed, 20
    assert_equal "5.71", Ships::Limits.format(limits.most)
    assert_equal H, limits.lapse
    assert_match(/of art \(designing and Lapse\)/, limits.reason)
  end

  test "unknown ai time cuts nothing" do
    limits = Ships::Limits.new(coded_seconds: 10 * H, ai_coding_seconds: nil)
    assert_equal 10 * H, limits.most
    assert_not limits.cut?
    assert_nil limits.reason
  end

  test "the reviewer's figure is used when it is above Hackatime's, never more than coded" do
    limits = Ships::Limits.new(coded_seconds: 10 * H, ai_coding_seconds: 3 * H, reviewer_ai_hours: 6)
    assert limits.ai_raised?
    assert_equal 6 * H, limits.ai_coding
    assert_equal 6 * H, limits.most
    assert_match(/the reviewer raised it to 6 h/, limits.reason)
    assert_equal 10 * H, Ships::Limits.new(coded_seconds: 10 * H, ai_coding_seconds: 0, reviewer_ai_hours: 40).ai_coding - 0
  end

  test "approving is held to the most, and the cut needs no reason but going lower does" do
    user = build_user(created_on: Date.new(2026, 11, 1))
    (1..3).each { |day| code(user, Date.new(2026, 11, day), H) }
    ship = submit_ship(make_project(user))
    ship.update_columns(ai_coding_seconds: H)
    reviewer = users(:onboarded)
    most = Ships::Limits.for(ship).most
    assert_equal 3 * H - 2400, most

    assert_raises(Ships::Approve::Invalid) { Ships::Approve.call(ship: ship, reviewer: reviewer, approved_seconds: 3 * H) }
    assert_equal most, Ships::Approve.seconds_from_hours(ship, "")
    assert_raises(Ships::Approve::Invalid) { Ships::Approve.call(ship: ship, reviewer: reviewer, approved_seconds: 1800) }
    ship.update_columns(ai_coding_seconds: 2 * H)
    assert_raises(Ships::Approve::Invalid) { Ships::Approve.call(ship: ship, reviewer: reviewer, approved_seconds: 3600) } # over a third is a rejection
    ship.update_columns(ai_coding_seconds: H)

    result = Ships::Approve.call(ship: ship, reviewer: reviewer, approved_seconds: most)
    assert result.approved?
    assert_equal "Hackatime has 1 h of AI coding on this project, which counts at a third (0.33 h).", ship.reload.approved_hours_reason
  end

  test "fetch! stores the ai coding seconds Hackatime reports for the ship's window" do
    user = build_user(created_on: Date.new(2026, 11, 1))
    (1..3).each { |day| code(user, Date.new(2026, 11, day), H) }
    ship = submit_ship(make_project(user))
    connection = HackatimeConnection.create!(user: user, hackatime_uid: "424242", access_token: "tok", scopes: "profile read", connected_at: Time.current)
    ship.update_columns(hackatime_projects: [ "proj" ])
    (ship.window_start_date..ship.window_end_date).each do |date|
      HackatimeDayWindow.create!(user: user, local_date: date, starts_at: date.in_time_zone("UTC"), ends_at: (date + 1).in_time_zone("UTC"), hackatime_uid: connection.hackatime_uid)
    end
    start = Time.utc(2026, 11, 1, 10).to_i
    asked = []
    client = Object.new
    client.define_singleton_method(:get_json) do |path, params|
      asked << [ path, params ]
      case path
      when "/api/v1/authenticated/project_time" then { "ai_seconds" => 60, "lapse_seconds" => 0 }
      when "/api/v1/users/my/stats" then { "total_seconds" => 0 }
      else
        next { "heartbeats" => [] } unless params[:start_time].start_with?("2026-11-01")

        { "heartbeats" => [ [ start, "ai coding" ], [ start + 90, "coding" ] ].map { |time, category| { "time" => time, "category" => category, "project" => "proj" } } }
      end
    end

    Ships::AiCoding.fetch!(ship, client_factory: ->(_) { client })

    assert_equal [ 90, 0, 0 ], [ ship.reload.ai_coding_seconds, ship.art_seconds, ship.lapse_seconds ]
    assert_equal "proj", asked.first.last[:projects]
  end
end
