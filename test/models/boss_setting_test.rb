require "test_helper"

class BossSettingTest < ActiveSupport::TestCase
  test "current creates the one row from game.yml the first time and reuses it" do
    assert_equal 0, BossSetting.count
    setting = BossSetting.current
    assert_equal [ 1, 500, 10_000 ], [ setting.id, setting.next_hp, setting.next_hp_per_hour_milli ]
    assert_equal "10", setting.next_hp_per_hour
    assert_equal 0, setting.lock_version
    assert_nil setting.names_seeded_at
    assert_no_difference("BossSetting.count") { assert_equal setting.id, BossSetting.current.id }
  end

  test "the defaults follow the config, not a hard-coded number" do
    config = Bosses::Config.current.with(start_hp: 800, start_hp_per_hour_milli: 2_500)
    Bosses::Config.instance_variable_set(:@current, config)
    setting = BossSetting.current
    assert_equal [ 800, 2_500 ], [ setting.next_hp, setting.next_hp_per_hour_milli ]
  ensure
    Bosses::Config.reset!
  end

  test "once the row exists, later config changes do not touch it (the admin owns it)" do
    BossSetting.current.update!(next_hp: 300, next_hp_per_hour_milli: 3_000)
    Bosses::Config.instance_variable_set(:@current, Bosses::Config.current.with(start_hp: 999))
    assert_equal 300, BossSetting.current.next_hp
  ensure
    Bosses::Config.reset!
  end

  test "current is race-safe: a second creator finds the row already there and nothing raises" do
    BossSetting.current
    # What the loser of the race does: INSERT ... ON CONFLICT DO NOTHING, then read.
    assert_nothing_raised do
      BossSetting.connection.execute("INSERT INTO boss_settings (id, next_hp, next_hp_per_hour_milli, lock_version, created_at, updated_at) " \
                                         "VALUES (1, 1, 100, 0, now(), now()) ON CONFLICT (id) DO NOTHING")
    end
    assert_equal 1, BossSetting.count
    assert_equal 500, BossSetting.find(1).next_hp, "the first row wins"
  end

  test "asking twice on an empty table ends with one row" do
    results = 2.times.map { BossSetting.current.id }
    assert_equal [ 1, 1 ], results
    assert_equal 1, BossSetting.count
  end

  test "it is a singleton: the database refuses any id but 1" do
    BossSetting.current
    assert_raises(ActiveRecord::StatementInvalid) do
      BossSetting.transaction(requires_new: true) do
        BossSetting.connection.execute("INSERT INTO boss_settings (id, next_hp, next_hp_per_hour_milli, lock_version, created_at, updated_at) " \
                                           "VALUES (2, 500, 10000, 0, now(), now())")
      end
    end
  end

  test "health and rate stay in the same ranges as a boss, in the model and the database" do
    setting = BossSetting.current
    [ 0, -5, 100_001 ].each { |hp| assert_not setting.tap { |row| row.next_hp = hp }.valid?, hp.to_s }
    [ 0, 99, 1_000_001 ].each { |rate| assert_not setting.tap { |row| row.next_hp_per_hour_milli = rate; row.next_hp = 500 }.valid?, rate.to_s }
    setting.reload
    assert_raises(ActiveRecord::StatementInvalid) { BossSetting.transaction(requires_new: true) { setting.update_columns(next_hp: 0) } }
    assert_raises(ActiveRecord::StatementInvalid) { BossSetting.transaction(requires_new: true) { setting.update_columns(next_hp_per_hour_milli: 50) } }
  end

  test "the rate is shown as whole HP or a short decimal" do
    assert_equal "10", BossSetting.format_rate(10_000)
    assert_equal "13.5", BossSetting.format_rate(13_500)
    assert_equal "3.333", BossSetting.format_rate(3_333)
    assert_equal "0.1", BossSetting.format_rate(100)
    assert_equal "1000", BossSetting.format_rate(1_000_000)
  end

  test "two admins saving at once: the second save is refused" do
    BossSetting.current
    first = BossSetting.find(1)
    second = BossSetting.find(1)
    first.update!(next_hp: 400)
    assert_raises(ActiveRecord::StaleObjectError) { second.update!(next_hp: 450) }
  end
end
