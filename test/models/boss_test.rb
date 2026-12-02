require "test_helper"
require_relative "../support/bosses_helper"

class BossTest < ActiveSupport::TestCase
  include BossesHelper

  SPAWNED = Time.utc(2026, 11, 13, 9)

  # A failed statement aborts the surrounding test transaction, so each attempt runs in a savepoint.
  def assert_db_rejects(error = ActiveRecord::StatementInvalid, **attrs)
    columns = { name: "Boss", hp: 500, hp_per_hour_milli: 10_000, number: 1000, spawned_at: SPAWNED, ended_at: SPAWNED + 1.day,
                created_at: Time.current, updated_at: Time.current }.merge(attrs)
    assert_raises(error, "#{attrs.inspect} should be rejected by the database") do
      Boss.transaction(requires_new: true) { Boss.insert_all!([ columns ]) }
    end
  end

  def build(**attrs)
    Boss.new({ name: "Boss", hp: 500, hp_per_hour_milli: 10_000, number: 1, spawned_at: SPAWNED }.merge(attrs))
  end

  test "a valid boss saves, is live, and exposes its health in HP and HP-seconds" do
    boss = make_boss
    assert_predicate boss, :live?
    assert_not boss.defeated?
    assert_equal :live, boss.phase
    assert_equal 500, boss.hp
    assert_equal 500 * 3600, boss.hp_seconds
    assert_equal 10_000, boss.hp_per_hour_milli
    assert_equal "Boss 1", boss.name
  end

  test "a boss with no picture uses the built-in one, with its size and alt text" do
    boss = make_boss
    assert_not_predicate boss, :art?
    assert_equal "bosses/placeholder.webp", boss.art_path
    assert File.exist?(Rails.root.join("app/assets/images/#{boss.art_path}")), "the built-in picture is on disk"
    assert_equal Boss::ARTS.fetch("placeholder"), boss.art_alt_text
    assert_equal [ 480, 376 ], boss.art_dimensions
  end

  test "a boss with a library picture serves it by id, versioned by the picture, and describes it with the picture's alt" do
    image = make_boss_image(alt: "A purple blob", width: 64, height: 32)
    boss = Boss.find(make_boss(boss_image: image).id)
    assert_predicate boss, :art?
    assert_equal "/bosses/#{boss.id}/art?v=#{image.sha256.first(12)}", boss.art_path
    assert_equal "A purple blob", boss.art_alt_text
    assert_equal [ 64, 32 ], boss.art_dimensions
  end

  test "the library picture is read without its bytes, however the boss is loaded" do
    boss = Boss.find(make_boss(boss_image: make_boss_image).id)
    assert_not boss.boss_image.has_attribute?(:content)
    assert_raises(ActiveModel::MissingAttributeError) { boss.boss_image.content }

    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/"boss_images"/) }
    Boss.includes(:boss_image).recent_first.map(&:art_path)
    ActiveSupport::Notifications.unsubscribe(subscriber)
    assert_predicate statements, :any?
    statements.each { |sql| assert_no_match(/"content"/, sql) }
  end

  test "model validations" do
    assert build.valid?
    assert_not build(name: "").valid?
    assert_not build(name: "   ").valid?
    assert_not build(name: "x" * 61).valid?
    assert build(name: "x" * 60).valid?
    assert_not build(hp: 0).valid?
    assert_not build(hp: -1).valid?
    assert_not build(hp: 1.5).valid?
    assert_not build(hp: nil).valid?
    assert_not build(hp: 100_001).valid?
    assert build(hp: 1).valid?
    assert build(hp: 100_000).valid?
    assert_not build(hp_per_hour_milli: 99).valid?
    assert_not build(hp_per_hour_milli: 1_000_001).valid?
    assert build(hp_per_hour_milli: 100).valid?
    assert build(hp_per_hour_milli: 1_000_000).valid?
    assert_not build(number: 0).valid?
    assert_not build(number: nil).valid?
    assert_not build(spawned_at: nil).valid?
  end

  test "the name is squished" do
    assert_equal "Sir Segfault the Unhandled", build(name: "  Sir   Segfault\n the  Unhandled ").tap(&:valid?).name
  end

  test "the number must be unique" do
    make_boss(number: 7, ended_at: SPAWNED + 1.hour)
    duplicate = build(number: 7)
    assert_not duplicate.valid?
    assert_includes duplicate.errors[:number], "has already been taken"
    assert_db_rejects(ActiveRecord::RecordNotUnique, number: 7)
  end

  test "the database holds the same limits on health and rate" do
    assert_db_rejects(hp: 0)
    assert_db_rejects(hp: 100_001)
    assert_db_rejects(hp_per_hour_milli: 99)
    assert_db_rejects(hp_per_hour_milli: 1_000_001)
    assert_db_rejects(ActiveRecord::NotNullViolation, hp: nil)
    assert_db_rejects(ActiveRecord::NotNullViolation, number: nil)
    assert_db_rejects(name: "   ")
    assert_db_rejects(name: "x" * 61)
  end

  test "exactly one boss can be live: the database refuses a second" do
    make_boss
    assert_raises(ActiveRecord::RecordNotUnique) { Boss.transaction(requires_new: true) { make_boss } }
    assert_db_rejects(ActiveRecord::RecordNotUnique, ended_at: nil, number: 2)
    assert_equal 1, Boss.live.count
  end

  test "any number of ended bosses can sit beside the one live boss" do
    make_boss(spawned_at: SPAWNED, defeated_at: SPAWNED + 1.hour)
    make_boss(spawned_at: SPAWNED + 1.hour, ended_at: SPAWNED + 2.hours)
    live = make_boss(spawned_at: SPAWNED + 2.hours)
    assert_equal [ live ], Boss.live.to_a
    assert_equal [ 3, 2, 1 ], Boss.recent_first.map(&:number)
  end

  test "ended_at can't be before spawned_at, in the model or the database" do
    assert_not build(ended_at: SPAWNED - 1.second).valid?
    assert build(ended_at: SPAWNED).valid?, "the same instant is allowed"
    assert_db_rejects(ended_at: SPAWNED - 1.second)
  end

  test "a defeat ends the boss: defeated_at needs ended_at, in the model and the database" do
    assert_not build(defeated_at: SPAWNED + 1.hour).valid?
    assert build(defeated_at: SPAWNED + 1.hour, ended_at: SPAWNED + 1.hour).valid?
    assert_db_rejects(defeated_at: SPAWNED + 1.hour, ended_at: nil, number: 2)
  end

  test "a defeat is final: it cannot be cleared or moved" do
    boss = make_boss(defeated_at: SPAWNED + 1.hour)
    assert_predicate boss, :defeated?
    assert_equal :defeated, boss.phase
    boss.defeated_at = nil
    assert_not boss.valid?
    assert_includes boss.errors[:defeated_at], "can't be changed once set"
    boss.reload.defeated_at = SPAWNED + 2.hours
    assert_not boss.valid?
  end

  test "an ended boss never comes back to life or moves its end" do
    boss = make_boss(ended_at: SPAWNED + 1.hour)
    assert_equal :ended, boss.phase, "ended without a defeat: a boss from before the chain"
    boss.ended_at = nil
    assert_not boss.valid?
    assert_includes boss.errors[:ended_at], "can't be changed once set"
    boss.reload.ended_at = SPAWNED + 2.hours
    assert_not boss.valid?
  end

  test "a live boss can be ended, once" do
    boss = make_boss
    boss.update!(defeated_at: SPAWNED + 3.hours, ended_at: SPAWNED + 3.hours)
    assert_equal :defeated, boss.reload.phase
  end

  test "scopes live and live_at are half open: the instant a boss ends belongs to its successor" do
    first = make_boss(spawned_at: SPAWNED, defeated_at: SPAWNED + 1.day)
    second = make_boss(spawned_at: SPAWNED + 1.day)
    assert_equal [ second ], Boss.live.to_a
    assert_equal [ first ], Boss.live_at(SPAWNED).to_a, "at spawned_at it is alive"
    assert_equal [ first ], Boss.live_at(SPAWNED + 1.day - 1.second).to_a
    assert_equal [ second ], Boss.live_at(SPAWNED + 1.day).to_a, "at ended_at it is the successor's"
    assert_equal [ second ], Boss.live_at(SPAWNED + 30.days).to_a, "a live boss has no end"
    assert_empty Boss.live_at(SPAWNED - 1.second).to_a
  end

  test "it holds no reference to a person" do
    assert_empty Boss.column_names.grep(/user|email|slack|name_of/), "bosses are not about a person"
    assert_not_includes Boss.column_names, "user_id"
  end

  test "the columns of the weekly design are still in the table but ignored by the model" do
    legacy = %w[starts_on ends_on closed_at hp_seconds art_key art_content art_width art_height art_byte_size art_sha256 art_alt]
    assert_empty legacy & Boss.column_names
    assert_equal legacy.sort, (legacy & ActiveRecord::Base.connection.columns(:bosses).map(&:name)).sort
  end

  test "a boss cannot be deleted while a ship points at it" do
    boss = make_boss
    ship_damage(users(:onboarded), 3600, boss: boss)
    assert_raises(ActiveRecord::InvalidForeignKey) { Boss.transaction(requires_new: true) { boss.delete } }
  end

  test "a picture in use cannot be deleted from the library" do
    image = make_boss_image
    make_boss(boss_image: image)
    assert_raises(ActiveRecord::InvalidForeignKey) { BossImage.transaction(requires_new: true) { image.delete } }
  end

  test "two admins saving the same boss: the second save is refused" do
    boss = make_boss
    stale = Boss.find(boss.id)
    boss.update!(name: "First")
    assert_raises(ActiveRecord::StaleObjectError) { stale.update!(name: "Second") }
    assert_equal "First", boss.reload.name
  end
end
