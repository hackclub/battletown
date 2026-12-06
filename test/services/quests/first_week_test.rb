require "test_helper"
require_relative "../../support/quests_helper"

class Quests::FirstWeekTest < ActiveSupport::TestCase
  include QuestsHelper

  START = Date.new(2026, 12, 10)

  test "the list is 21 valid quests, one of each difficulty on each of 7 days" do
    config = Quests::Config.current
    assert_equal 21, Quests::FirstWeek::QUESTS.size
    Quests::FirstWeek::QUESTS.group_by(&:first).each_value do |day|
      assert_equal config.tiers.sort, day.map { |row| row[1] }.sort
    end
    assert_equal 7, Quests::FirstWeek::QUESTS.map(&:first).uniq.size
    assert_equal 21, Quests::FirstWeek::QUESTS.map { |row| row[2] }.uniq.size

    Quests::FirstWeek::QUESTS.each do |offset, difficulty, title, description|
      quest = Quest.new(starts_on: Date.new(2099, 1, 1) + offset, title: title, description: description, difficulty: difficulty)
      assert quest.valid?, "#{title}: #{quest.errors.full_messages.to_sentence}"
    end
  end

  test "it loads 21 daily quests over 7 days from the start day" do
    assert_difference -> { Quest.daily.count }, 21 do
      assert_equal 21, Quests::FirstWeek.call(start: START)
    end
    assert_equal START..(START + 6), Quest.daily.minimum(:starts_on)..Quest.daily.maximum(:starts_on)
    assert_equal [ 3 ], Quest.daily.group(:starts_on).count.values.uniq
  end

  test "running it twice adds nothing the second time" do
    Quests::FirstWeek.call(start: START)
    assert_no_difference -> { Quest.count } do
      assert_equal 0, Quests::FirstWeek.call(start: START + 3)
    end
  end

  test "it does not turn the quests flag on" do
    Quests::FirstWeek.call(start: START)
    assert_not Flipper.enabled?(:quests)
  end
end
