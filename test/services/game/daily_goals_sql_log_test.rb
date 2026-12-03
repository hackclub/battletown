require "test_helper"
require_relative "../../support/coins_helper"

# Privacy: the daily goal is a number the player chose. Saving it must never put the number (or the date it starts on) into the SQL text, which a debug
# SQL log prints in full and an ActiveRecord error carries in its message; as binds they are hidden by filter_parameters (:personal_goal). The same
# defect test/services/image_store_sql_log_review_security_test.rb guards against for insert_all.
class Game::DailyGoalsSqlLogTest < ActiveSupport::TestCase
  include CoinsHelper

  NOW = Time.utc(2026, 11, 14, 12)

  def sql_log
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    logger.level = Logger::DEBUG
    original = ActiveRecord::Base.logger
    ActiveRecord::Base.logger = logger
    yield
    io.string
  ensure
    ActiveRecord::Base.logger = original
  end

  test "saving a goal, saving it again and the settle that reads it never print the minutes or the date" do
    user = build_user(created_on: Date.new(2026, 10, 1))
    log = sql_log do
      Game::DailyGoals.change(user, 437, now: NOW)
      Game::DailyGoals.change(user, 433, now: NOW) # the same day again: an update of the same row
      Game::DailyGoals.for(user).minutes_on(Date.new(2026, 11, 15))
    end
    assert_equal 433, DailyGoal.find_by!(user_id: user.id).personal_goal_minutes
    assert_match(/daily_goals/, log, "the statements were logged")
    assert_no_match(/\b43[37]\b/, log)
    assert_not_includes log, "2026-11-15"
    assert_includes log, "[FILTERED]"
  end

  test "two saves racing for the same new row: the loser retries and updates it" do
    user = build_user(created_on: Date.new(2026, 10, 1))
    starts_on = Hours::Days.today(user, now: NOW) + 1
    original = DailyGoal.method(:find_or_initialize_by)
    raced = false
    DailyGoal.define_singleton_method(:find_or_initialize_by) do |**attributes|
      unless raced
        raced = true
        DailyGoal.create!(user_id: user.id, personal_goal_starts_on: starts_on, personal_goal_minutes: 90) # the other request wins
        next new(**attributes)
      end
      original.call(**attributes)
    end
    assert Game::DailyGoals.change(user, 30, now: NOW).ok
    assert_equal [ [ starts_on, 30 ] ], DailyGoal.where(user_id: user.id).pluck(:personal_goal_starts_on, :personal_goal_minutes)
  ensure
    DailyGoal.singleton_class.remove_method(:find_or_initialize_by) if DailyGoal.singleton_class.method_defined?(:find_or_initialize_by, false)
  end
end
