require "test_helper"

class WeekActivityTest < ActiveSupport::TestCase
  test "a week's figure is stored once, keyed by its Friday" do
    WeekActivity.create!(week_starts_on: Date.new(2026, 11, 13), shipped_seconds: 180_000)
    assert_equal 180_000, WeekActivity.find(Date.new(2026, 11, 13)).shipped_seconds
    assert_raises(ActiveRecord::RecordNotUnique) do
      WeekActivity.transaction(requires_new: true) { WeekActivity.create!(week_starts_on: Date.new(2026, 11, 13), shipped_seconds: 1) }
    end
  end

  test "the week must be a Friday and the seconds not negative, in the model and the database" do
    assert_not WeekActivity.new(week_starts_on: Date.new(2026, 11, 14), shipped_seconds: 0).valid?
    assert_not WeekActivity.new(week_starts_on: Date.new(2026, 11, 13), shipped_seconds: -1).valid?
    assert_not WeekActivity.new(week_starts_on: nil, shipped_seconds: 0).valid?
    assert WeekActivity.new(week_starts_on: Date.new(2026, 11, 13), shipped_seconds: 0).valid?
    assert_raises(ActiveRecord::StatementInvalid) do
      WeekActivity.transaction(requires_new: true) do
        WeekActivity.connection.execute("INSERT INTO week_activities (week_starts_on, shipped_seconds, created_at) VALUES ('2026-11-14', 5, now())")
      end
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      WeekActivity.transaction(requires_new: true) do
        WeekActivity.connection.execute("INSERT INTO week_activities (week_starts_on, shipped_seconds, created_at) VALUES ('2026-11-13', -5, now())")
      end
    end
  end

  test "INSERT ... ON CONFLICT DO NOTHING keeps the first figure, which is how it is frozen" do
    sql = "INSERT INTO week_activities (week_starts_on, shipped_seconds, created_at) VALUES ('2026-11-13', %d, now()) ON CONFLICT (week_starts_on) DO NOTHING"
    WeekActivity.connection.execute(format(sql, 111))
    WeekActivity.connection.execute(format(sql, 222))
    assert_equal 111, WeekActivity.find(Date.new(2026, 11, 13)).shipped_seconds
  end

  test "it is an aggregate: no user, no name, nothing per person" do
    assert_equal %w[created_at shipped_seconds week_starts_on], WeekActivity.column_names.sort
  end
end
