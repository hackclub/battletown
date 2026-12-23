require "test_helper"

# db/seeds.rb runs on every `db:prepare` of a new database, in CI (`db:seed:replant`) and by hand, so it must be safe to run any number of times.
class Bosses::SeedsFileTest < ActiveSupport::TestCase
  def run_seeds = capture_io { load Rails.root.join("db/seeds.rb") }

  test "a fresh database gets the settings, the silly names and boss 1, and nothing else about the chain" do
    run_seeds

    assert_equal 1, Boss.count
    boss = Boss.sole
    assert_equal [ 1, 500, 10_000, nil ], [ boss.number, boss.hp, boss.hp_per_hour_milli, boss.ended_at ]
    assert_equal Bosses::DefaultNames.all.size, BossName.count
    assert_includes BossName.pluck(:name), boss.name
    assert_equal 0, BossImage.count, "pictures are uploaded by staff; with none, the built-in art is used"
    assert_nil boss.boss_image_id
  end

  test "running the seeds again changes nothing, and never undoes staff's edits to the names" do
    run_seeds
    BossName.where(name: Bosses::DefaultNames.all.first).destroy_all
    BossName.create!(name: "Staff's Own Boss")
    names = BossName.pluck(:name).sort
    boss = Boss.sole

    run_seeds

    assert_equal names, BossName.pluck(:name).sort
    assert_equal [ boss.id ], Boss.pluck(:id)
  end

  test "seeds do not replace a live boss that is already there" do
    existing = Boss.create!(name: "Already here", number: 7, hp: 40, hp_per_hour_milli: 2_000, spawned_at: Time.utc(2026, 11, 30))

    run_seeds

    assert_equal [ existing.id ], Boss.pluck(:id)
    assert_equal [ 40, 2_000 ], Boss.sole.then { |boss| [ boss.hp, boss.hp_per_hour_milli ] }
  end
end
