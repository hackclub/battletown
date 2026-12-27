require "test_helper"
require_relative "../../support/shop_helper"

# The numbers behind the calendar's pace chart (Dashboard::PaceChart): inside the frame, a line for each pace on offer, its words.
class Dashboard::PaceChartTest < ActiveSupport::TestCase
  include ShopTestHelper

  setup do
    @user = users(:onboarded) # T-shirt, 50 coins at 10 an hour
    @user.update_columns(pace_minutes: 60)
    Flipper.enable(:dashboard_v2)
  end

  def chart(now: Time.utc(2026, 12, 25, 12)) = Dashboard::Presenter.new(user: @user.reload, now: now).pace_chart # seven days left

  test "nil with the flag off, with no prize and with nothing left to earn" do
    Flipper.disable(:dashboard_v2)
    assert_nil chart
    Flipper.enable(:dashboard_v2)
    @user.update_columns(prize_key: nil)
    assert_nil chart
    @user.update_columns(prize_key: "tshirt")
    give_coins(@user, 50)
    assert_nil chart
  end

  test "one line for each pace the calendar offers: the lowest that gets there and the goal pace, never one too slow" do
    result = chart
    assert_equal [ 45, 60 ], result.lines.map(&:minutes)
    assert_equal [ :fast, :goal ], result.lines.map(&:kind)
    assert_equal "0 0 330 215", result.view_box
    assert_equal 50, result.price_coins
  end

  test "everything stays inside the frame and every line lands: it ends on the price line" do
    result = chart
    coordinates = result.lines.flat_map { |line| [ line.end_x.to_f, line.label_x.to_f ] } + result.labels.map { |label| label.x.to_f }
    assert(coordinates.all? { |x| x.between?(0, Dashboard::PaceChart::WIDTH) })
    landing = result.lines
    assert(landing.all? { |line| line.end_y.to_f == result.price_y.to_f })
    assert_nil result.lines.find { |line| line.kind == :slow }
    assert_operator result.start_y, :>, result.price_y, "they start below the price"
    assert_operator result.start_y, :<, result.base_y, "and above the floor"
    assert_operator landing.map { |line| line.end_x.to_f }, :==, landing.map { |line| line.end_x.to_f }.sort.reverse, "the slower the pace the further right it lands"
  end

  test "the words say where they are, the price and every line, and no dollars" do
    sentences = chart.description
    assert_match(/\AYou started today at about \d+ coins\. The .+ costs 50 coins\.\z/, sentences.first)
    assert_equal 3, sentences.size
    assert(sentences.any? { |text| text.match?(/\AAt 1 hour a day you get it around 29 Dec\.\z/) })
    assert(sentences.none? { |text| text.include?("would not get it") })
    assert_not(sentences.any? { |text| text.include?("$") })
  end

  test "the frame's labels: the prize and its price, today, the program's end, and where they are now" do
    texts = chart.labels.map(&:text)
    assert_includes texts, "today"
    assert_includes texts, "program ends 31 Dec"
    assert(texts.any? { |text| text.match?(/ · 50 coins\z/) })
    assert(texts.any? { |text| text.match?(/\A\d+ coins at today's start\z/) })
  end
end
