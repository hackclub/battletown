require "test_helper"
require_relative "../support/ships_test_support"

class ReviewQueueTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  setup do
    @user = User.create!(hca_uid: "rq-#{SecureRandom.hex(3)}", display_name: "Zelda Teenager", email: "zelda-#{SecureRandom.hex(3)}@example.test", time_zone: "UTC")
    @project = Project.create!(user: @user, name: "Secret Moon Farm", kind: "game")
    4.times do |i|
      insert_ship_sql!(raw_ship_values(@user, Project.create!(user: @user, name: "Another Name #{i}", kind: "game"),
                                       status: "approved", approved_seconds: 1800, submitted_at: 3.hours.ago, reviewed_at: 1.hour.ago))
    end
    insert_ship_sql!(raw_ship_values(@user, @project, status: "submitted", submitted_at: 2.hours.ago))
  end

  test "signed out, /queue and every style answer 200 and name nobody" do
    [ review_queue_path, *(1..5).map { |n| review_queue_path(style: n) } ].each do |path|
      get path
      assert_response :success, path
      assert_select "title", /Review queue/
      %w[Zelda Teenager Secret\ Moon Another\ Name].each { |text| assert_not_includes response.body, text, "#{path} leaks #{text}" }
    end
  end

  test "the style is picked by ?style and defaults to 1; the switcher shows with ?style only" do
    get review_queue_path(style: 3)
    assert_select ".queue-style-3"
    assert_select ".queue-switcher a[aria-current=page]", text: "3"
    get review_queue_path(style: 9)
    assert_select ".queue-style-1"
    get review_queue_path
    assert_select ".queue-style-1"
    assert_select ".queue-switcher", count: 0
  end

  test "/queue is not a referral slug" do
    assert_not_includes Rails.application.config_for(:referrals)[:referrals].map { |r| r[:slug] }, "queue"
  end
end
