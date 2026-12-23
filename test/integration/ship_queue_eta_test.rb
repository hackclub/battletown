require "test_helper"
require_relative "../support/ships_test_support"

# The waiting ship's page shows how long it has waited, its place in line and an expected date, to its owner only, and never another player.
class ShipQueueEtaTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  NOW = Time.utc(2026, 11, 10, 17)

  setup do
    OmniAuth.config.test_mode = true
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @user = users(:onboarded)
    @other = users(:new_user)
    @other.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @other.profile.update_columns(display_name: "Zelda Secretname") if @other.respond_to?(:profile) && @other.profile
    @mine_project = make_project(@user, name: "My Farm", hackatime: nil)
    @ahead_project = make_project(@other, name: "Hidden Dragon Project", hackatime: nil)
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

  def waiting_ship(user, project, at)
    insert_ship_sql!(raw_ship_values(user, project, submitted_at: at, created_at: at, updated_at: at))
    Ship.where(user_id: user.id, project_id: project.id).last
  end

  # `reviews` ships decided by measured people in the last 7 days, so the page's real count path runs.
  def decide_reviews(reviews, at: NOW)
    reviews.times do |i|
      insert_ship_sql!(raw_ship_values(@other, make_project(@other, name: "Done #{i}", hackatime: nil), status: "approved", approved_seconds: 3600,
                                       submitted_at: at - 2.days, reviewed_at: at - 1.day, created_at: at - 2.days, updated_at: at - 1.day))
    end
  end

  def view(ship, at: NOW)
    travel_to(at) { get ship_path(ship) }
  end

  test "the owner sees the wait, the place and the expected date" do
    waiting_ship(@other, @ahead_project, NOW - 5.hours)
    mine = waiting_ship(@user, @mine_project, NOW - 3.hours)
    sign_in_as @user
    decide_reviews(7)
    view(mine)
    assert_response :success
    facts = css_select(".ship-queue dd").map { |node| node.text.squish }
    assert_equal [ "about 3 hours", "2nd", "about Nov 12, 2026" ], facts
    assert_not_includes response.body, "Hidden Dragon Project"
    assert_not_includes response.body, "Zelda Secretname"
  end

  test "too few recent reviews shows the wait and place but no date" do
    mine = waiting_ship(@user, @mine_project, NOW - 3.hours)
    sign_in_as @user
    decide_reviews(2)
    view(mine)
    assert_equal [ "about 3 hours", "1st" ], css_select(".ship-queue dd").map { |node| node.text.squish }
    assert_select ".ship-queue dt", text: "Expected review", count: 0
  end

  test "the date skips the closure" do
    mine = waiting_ship(@user, @mine_project, Time.utc(2026, 12, 23, 12))
    sign_in_as @user
    decide_reviews(7, at: Time.utc(2026, 12, 23, 17))
    view(mine, at: Time.utc(2026, 12, 23, 17))
    # 7 reviews in the 7 days is 1 a day and the ship is 1st: one day on is Dec 24, which is open.
    assert_equal "about Dec 24, 2026", css_select(".ship-queue dd").last.text.squish
    # Third in line at that pace is 3 days: Dec 24, then past the closure to Jan 4 and Jan 5 (never Dec 25 to Jan 3).
    waiting_ship(@other, @ahead_project, Time.utc(2026, 12, 22, 12))
    waiting_ship(@other, make_project(@other, name: "Another", hackatime: nil), Time.utc(2026, 12, 22, 13))
    view(mine, at: Time.utc(2026, 12, 23, 17))
    assert_equal "about Jan 5, 2027", css_select(".ship-queue dd").last.text.squish
  end

  test "a sent-back ship shows no queue block" do
    mine = waiting_ship(@user, @mine_project, NOW - 3.hours)
    mine.update_columns(status: "changes_needed", reviewed_at: NOW, rejection_reason: "Needs work")
    sign_in_as @user
    decide_reviews(14)
    view(mine)
    assert_response :success
    assert_select ".ship-queue", count: 0
  end

  test "another player cannot open the ship, so cannot see its place" do
    theirs = waiting_ship(@other, @ahead_project, NOW - 5.hours)
    sign_in_as @user
    decide_reviews(14)
    view(theirs)
    assert_response :not_found
    assert_not_includes response.body, "ship-queue"
  end
end
