require "test_helper"
require_relative "../../support/merch_helper"

class MerchTrack::TrackTest < ActiveSupport::TestCase
  include MerchHelper

  def week_number(number) = Game::Weeks.for(WEEK_START + (7 * (number - 1)))

  test "week N earns item N, counted from the event's first Friday" do
    assert_equal 0, MerchTrack::Track.index_for(week_number(1))
    assert_equal 3, MerchTrack::Track.index_for(week_number(4))
    assert_equal %w[week_1_sticker week_2_item week_3_item week_4_item], (1..4).map { |n| MerchTrack::Track.item_for(week_number(n), config: config).key }
  end

  test "a week before the event, or past the list, has no item unless the last one repeats" do
    assert_nil MerchTrack::Track.item_for(Game::Weeks.for(WEEK_START - 7), config: config)
    assert_nil MerchTrack::Track.item_for(week_number(5), config: config)
    assert_equal "week_4_item", MerchTrack::Track.item_for(week_number(9), config: config(after_last_week: "repeat_last")).key
  end

  test "the track lists the first weeks from the calendar with their dates, with no boss in existence" do
    assert_equal 0, Boss.count
    rows = MerchTrack::Track.weeks(config: config, today: Date.new(2026, 11, 1))
    assert_equal [ 1, 2, 3, 4 ], rows.map(&:number)
    assert_equal [ Date.new(2026, 11, 13), Date.new(2026, 11, 20), Date.new(2026, 11, 27), Date.new(2026, 12, 4) ], rows.map { |row| row.week.starts_on }
    assert_equal rows.map { |row| row.week.starts_on + 6 }, rows.map { |row| row.week.ends_on }
  end

  # The old track counted boss rows, so a Friday nobody made a boss for moved every later week up by one.
  test "boss rows do not shift or skip anything: a missing Friday still leaves week 3 as week 3" do
    make_boss(number: 1, spawned_at: Time.utc(2026, 11, 13), ended_at: Time.utc(2026, 11, 20))
    make_boss(number: 2, spawned_at: Time.utc(2026, 11, 27))
    rows = MerchTrack::Track.weeks(config: config, today: Date.new(2026, 11, 28))
    assert_equal [ 1, 2, 3, 4 ], rows.map(&:number)
    assert_equal Date.new(2026, 11, 27), rows.find { |row| row.number == 3 }.week.starts_on
    assert_equal "week_3_item", MerchTrack::Track.item_for(Game::Weeks.for(Date.new(2026, 11, 28)), config: config).key
  end

  test "with repeat_last the track grows with the calendar, one row for each week that has begun after the list" do
    repeat = config(after_last_week: "repeat_last")
    assert_equal 4, MerchTrack::Track.weeks(config: repeat, today: Date.new(2026, 12, 5)).size
    rows = MerchTrack::Track.weeks(config: repeat, today: Date.new(2026, 12, 24))
    assert_equal [ 1, 2, 3, 4, 5, 6 ], rows.map(&:number)
    assert_equal "week_4_item", rows.last.item.key
  end

  test "a week of the Friday-to-Thursday calendar is the same for everyone: the Thursday and the Friday belong to different weeks" do
    thursday = Game::Weeks.for(Date.new(2026, 11, 19))
    friday = Game::Weeks.for(Date.new(2026, 11, 20))
    assert_equal [ 1, 2 ], [ thursday.number, friday.number ]
  end
end
