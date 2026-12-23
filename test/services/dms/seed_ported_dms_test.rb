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

  test "the seeded copy reads right for every number it is filled with: the right article, and one minute is singular" do
    bonuses = [ "8%", "8.3%", "10%", "11.7%", "12.5%", "18%" ]
    streak = dm_row("cheer").variants.find_by!(label: "streak").body
    bonuses.each do |bonus|
      text = Dms::Template.render(streak, { minutes_text: "20 minutes", streak_line: "That's day 1 of a new streak.", next_day: 2, next_bonus_text: Dms::Words.with_article(bonus) })
      assert_includes text, "worth #{Dms::Words.article(bonus)} #{bonus} bonus", bonus
      assert_no_match(/\ba (8|11|18)/, text)
    end
    assert_equal "an 8.3%", Dms::Words.with_article("8.3%")

    one = Dms::Template.render(streak, { minutes_text: "1 minute", streak_line: "x", next_day: 2, next_bonus_text: "an 8%" })
    assert_includes one, "1 minute logged"
    assert_no_match(/minutes? minutes?/, one)

    first = dm_row("milestone_first_session").variants.first.body
    assert_includes Dms::Template.render(first, { minutes_text: "1 minute", prize_tail: "" }), "with 1 minute of coding to start your streak"
  end

  test "the copy and the sentences it is filled with are in US English" do
    british = /cancelled|colour|favourite|organis|recognis|centre|grey/i
    copy = DmVariant.joins(:dm_message).where(dm_messages: { key: KEYS }).pluck(:body) + SeedPortedDms::MESSAGES.map { |message| message[:description] }
    copy.each { |text| assert_no_match british, text }
    user = player(prize_key: "tshirt")
    give_coins(user, 500)
    # "Armoury" is the shop's name on the site; the dashboard says "Spend them in the armoury." in the same words.
    assert_includes Dms::Progress.line(user), "Spend them in the armoury."
    assert_no_match british, Dms::Progress.line(user)
  end

  test "the progress copy puts the unit once: 150 of 400 coins, never 150 coins of 400 coins" do
    half = dm_row("milestone_halfway").variants.first.body
    text = Dms::Template.render(half, { coins_of_price: Dms::Progress.coins_of_text(150, 400), prize: "Raspberry Pi 5" })
    assert_equal "Halfway there! You have 150 of 400 coins toward your *Raspberry Pi 5*.", text
    assert_equal "1 of 1 coin", Dms::Progress.coins_of_text(1, 1)
  end

  test "the migration can be rolled back while nothing was offered" do
    ActiveRecord::Migration.suppress_messages { SeedPortedDms.new.down }
    assert_empty DmMessage.where(key: KEYS)
  end
end
