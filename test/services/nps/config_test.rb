require "test_helper"

class Nps::ConfigTest < ActiveSupport::TestCase
  test "the shipped settings are the owner's: ask every 3 days, first ask after 24 hours, 3 dismissals stretch it to 7 days" do
    config = Nps::Config.current
    assert_equal [ 3, 24, 3, 7 ], [ config.interval_days, config.first_ask_after_hours, config.dismiss_backoff_after, config.backoff_interval_days ]
    assert_equal 90, config.comment_retention_days
  end

  test "the waits are whole seconds, so a daylight saving change never moves them" do
    config = Nps::Config.current
    assert_equal [ 3 * 86_400, 7 * 86_400, 24 * 3600 ], [ config.interval, config.backoff_interval, config.first_ask_after ]
  end

  test "the removed settings are gone" do
    keys = Rails.application.config_for(:game).fetch(:nps).keys
    assert_empty keys & %i[cooldown_days_after_answer max_prompts_without_answer idle_days_reset active_minutes active_days presence_hours presence_write_minutes
                           presence_retention_days max_dms_without_answer dm_default_local_time dm_max_wait_hours token_ttl_days]
  end

  test "a missing, zero or malformed value is refused with the key named" do
    raw = Rails.application.config_for(:game).fetch(:nps)
    assert_raises(KeyError) { Nps::Config.from_hash(raw.except(:first_ask_after_hours)) }
    error = assert_raises(ArgumentError) { Nps::Config.from_hash(raw.merge(interval_days: 0)) }
    assert_match(/interval_days/, error.message)
    assert_raises(ArgumentError) { Nps::Config.from_hash(raw.merge(backoff_interval_days: "7")) }
  end
end
