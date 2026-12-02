require "test_helper"
require_relative "../../support/bosses_helper"

# Picking the picture and the name of the next boss: random, never a repeat while there is a choice, and never a failure for an empty list.
class Bosses::PoolTest < ActiveSupport::TestCase
  include BossesHelper

  def names(*list) = list.each { |name| BossName.create!(name: name) }

  test "no pictures and no names: the built-in art and just Boss" do
    assert_equal [ nil, "Boss" ], Bosses::Pool.pick
    assert_equal [ nil, "Boss" ], Bosses::Pool.pick(number: 8)
  end

  test "the next number defaults to one more than the previous boss" do
    previous = make_boss(number: 4)
    assert_equal [ nil, "Boss" ], Bosses::Pool.pick(previous: previous)
  end

  test "all pictures disabled behaves like an empty library" do
    make_boss_image(enabled: false)
    make_boss_image(enabled: false)
    assert_nil Bosses::Pool.pick.first
  end

  test "only enabled pictures are ever picked" do
    on = make_boss_image(enabled: true)
    make_boss_image(enabled: false)
    make_boss_image(enabled: false)
    50.times { assert_equal on.id, Bosses::Pool.pick.first }
  end

  test "a picture with the generic default description is still in the pool" do
    image = make_boss_image(alt: nil)
    assert_equal BossImage::DEFAULT_ALT, image.alt
    assert_equal image.id, Bosses::Pool.pick.first
  end

  test "one picture repeats, there being no alternative" do
    only = make_boss_image
    previous = make_boss(boss_image: only)
    assert_equal only.id, Bosses::Pool.pick(previous: previous).first
  end

  test "with three pictures the previous boss's is never picked again, across many seeded draws" do
    images = Array.new(3) { make_boss_image }
    previous = make_boss(boss_image: images.first)
    picks = Array.new(200) { |seed| Bosses::Pool.pick(previous: previous, random: Random.new(seed)).first }
    assert_not_includes picks, images.first.id
    assert_equal images.drop(1).map(&:id).sort, picks.uniq.sort, "both others come up"
  end

  test "with no previous boss every enabled picture can come up" do
    images = Array.new(3) { make_boss_image }
    picks = Array.new(100) { |seed| Bosses::Pool.pick(random: Random.new(seed)).first }
    assert_equal images.map(&:id).sort, picks.uniq.sort
  end

  test "one name repeats, there being no alternative" do
    names "Gary the Garbage Collector"
    previous = make_boss(name: "Gary the Garbage Collector")
    assert_equal "Gary the Garbage Collector", Bosses::Pool.pick(previous: previous).last
  end

  test "with two names the previous boss's is never picked again, ignoring case, across 200 seeded draws" do
    names "The Null Pointer", "Lord Merge Conflict"
    previous = make_boss(name: "the NULL pointer")
    picks = Array.new(200) { |seed| Bosses::Pool.pick(previous: previous, random: Random.new(seed)).last }
    assert_equal [ "Lord Merge Conflict" ], picks.uniq
  end

  test "a name that is the previous one under another case does not count as a second choice" do
    names "Sir Segfault"
    previous = make_boss(name: "SIR SEGFAULT")
    assert_equal "Sir Segfault", Bosses::Pool.pick(previous: previous).last
  end

  test "the same seed gives the same boss" do
    Array.new(3) { make_boss_image }
    names "A", "B", "C", "D"
    assert_equal Bosses::Pool.pick(random: Random.new(7)), Bosses::Pool.pick(random: Random.new(7))
  end

  test "it reads ids, never the picture bytes" do
    make_boss_image
    sql = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| sql << payload[:sql] }
    Bosses::Pool.pick
    ActiveSupport::Notifications.unsubscribe(subscriber)
    assert(sql.none? { |statement| statement.match?(/"content"|boss_images"\.\*/) }, sql.inspect)
  end
end
