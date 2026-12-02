require "test_helper"

class Nps::ConfigTest < ActiveSupport::TestCase
  test "the shipped settings are the owner's: ask every 3 days, first ask after 24 hours, 3 dismissals stretch it to 7 days" do
    config = Nps::Config.current
    assert_equal [ 3, 24, 3, 7 ], [ config.interval_days, config.first_ask_after_hours, config.dismiss_backoff_after, config.backoff_interval_days ]
    assert_equal [ 24, 5, 7 ], [ config.presence_hours, config.presence_write_minutes, config.presence_retention_days ]
    assert_equal [ 3, "17:00", 30 ], [ config.max_dms_without_answer, config.dm_default_local_time, config.dm_max_wait_hours ]
    assert_equal [ 15 * 60, 7, 90 ], [ config.active_seconds, config.active_days, config.comment_retention_days ]
  end

  test "the waits are whole seconds, so a daylight saving change never moves them" do
    config = Nps::Config.current
    assert_equal [ 3 * 86_400, 7 * 86_400, 24 * 3600, 5 * 60 ], [ config.interval, config.backoff_interval, config.presence_window, config.presence_write_every ]
  end

  test "the removed settings are gone" do
    keys = Rails.application.config_for(:game).fetch(:nps).keys
    assert_empty keys & %i[cooldown_days_after_answer max_prompts_without_answer idle_days_reset]
  end

  test "a missing, zero or malformed value is refused with the key named" do
    raw = Rails.application.config_for(:game).fetch(:nps)
    assert_raises(KeyError) { Nps::Config.from_hash(raw.except(:presence_hours)) }
    assert_raises(ArgumentError) { Nps::Config.from_hash(raw.merge(interval_days: 0)) }
    error = assert_raises(ArgumentError) { Nps::Config.from_hash(raw.merge(dm_default_local_time: "5pm")) }
    assert_match(/dm_default_local_time/, error.message)
  end
end
