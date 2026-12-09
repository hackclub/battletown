require "test_helper"
require_relative "../../support/ported_dms_helper"

# The migration that seeds the ported DMs: all off, valid, one wording that renders, and each variant carries the GIF pool of its Save Point key.
class Dms::SeedPortedDmsTest < ActiveSupport::TestCase
  include PortedDmsHelper

  POOLS = {
    %w[cheer progress] => "celebration",
    %w[cheer streak] => "nudge.cheer_streak",
    %w[streak_saver default] => "celebration",
    %w[milestone_first_session default] => "celebration",
    %w[milestone_halfway default] => "celebration",
    %w[plugin_setup default] => "nudge.plugin"
  }.freeze

  setup { seed_ported }

  test "every ported message is seeded off, valid, and runs twice without duplicates" do
    assert_equal KEYS.sort, DmMessage.where(key: KEYS).pluck(:key).sort
    assert_equal [ false ], DmMessage.where(key: KEYS).pluck(:enabled).uniq
    DmMessage.where(key: KEYS).each { |seeded| assert seeded.valid?, seeded.key; seeded.variants.each { |variant| assert variant.valid?, variant.label } }

    count = DmVariant.count
    ActiveRecord::Migration.suppress_messages { SeedPortedDms.new.up }
    assert_equal count, DmVariant.count
  end

  test "each seeded variant has the GIF pool of its Save Point key" do
    POOLS.each do |(key, label), pool_key|
      variant = dm_row(key).variants.find_by!(label: label)
      assert_not_empty Dms::Gifs.pool(pool_key), pool_key
      assert_equal Dms::Gifs.pool(pool_key), variant.gifs, "#{key}/#{label} should carry #{pool_key}"
    end
    assert_equal POOLS.keys.sort, DmVariant.joins(:dm_message).where(dm_messages: { key: KEYS }).pluck("dm_messages.key", :label).sort
  end

  test "the migration can be rolled back while nothing was offered" do
    ActiveRecord::Migration.suppress_messages { SeedPortedDms.new.down }
    assert_empty DmMessage.where(key: KEYS)
  end
end
