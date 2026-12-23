require "test_helper"
require Rails.root.join("db/migrate/20261202050000_add_week_starts_on_to_merch_claims")

# The first migration of the boss chain release: merch claims belong to a calendar week (the Friday it starts on). Run inside the test
# transaction (PostgreSQL DDL is transactional); the real migration builds its index CONCURRENTLY, which cannot run inside a transaction, so
# the test builds it the ordinary way, which is the only difference.
class MerchWeekMigrationTest < ActiveSupport::TestCase
  class InTransaction < AddWeekStartsOnToMerchClaims
    def add_index(table, columns, **options) = super(table, columns, **options.except(:algorithm))
  end

  NOW = Time.utc(2026, 12, 1, 12)

  setup do
    @migration = InTransaction.new
    @user = users(:onboarded)
    @other = users(:new_user)
  end

  # A statement prepared against the changed table must not fail the next test on this worker ("cached plan must not change result type").
  teardown do
    MerchClaim.reset_column_information
    ActiveRecord::Base.connection_pool.connections.each(&:clear_cache!)
  end

  def connection = ActiveRecord::Base.connection

  def migrate(direction) = ActiveRecord::Migration.suppress_messages { @migration.public_send(direction) }

  # A boss of the weekly design (starts_on set) written the way the old code did, on the current table.
  def legacy_boss(starts_on)
    connection.execute(
      "INSERT INTO bosses (name, art_key, starts_on, ends_on, hp_seconds, hp, hp_per_hour_milli, number, spawned_at, ended_at, created_at, updated_at) " \
      "VALUES ('Old #{starts_on}', 'placeholder', '#{starts_on}', '#{starts_on + 6}', 1800000, 500, 1000, #{starts_on.yday}, '#{starts_on}', '#{starts_on + 7}', now(), now()) RETURNING id"
    ).getvalue(0, 0).to_i
  end

  # `execute`, not `select_value`: a read would be served from the query cache and a repeated INSERT would never reach the database.
  def claim(user, boss_id, week: nil)
    connection.execute(
      "INSERT INTO merch_claims (user_id, boss_id, week_starts_on, item_key, item_name, status, claimed_at, created_at, updated_at) " \
      "VALUES (#{user.id}, #{boss_id}, #{week ? "'#{week}'" : 'NULL'}, 'k', 'Item', 'requested', now(), now(), now()) RETURNING id"
    ).getvalue(0, 0).to_i
  end

  def week_of(id) = connection.select_value("SELECT week_starts_on FROM merch_claims WHERE id = #{id}")&.to_s

  test "the backfill gives every claim its boss's first day and leaves a claim that already has a week alone" do
    first = legacy_boss(Date.new(2026, 11, 13))
    second = legacy_boss(Date.new(2026, 11, 20))
    a = claim(@user, first)
    b = claim(@user, second)
    kept = claim(@other, second, week: Date.new(2026, 11, 20))

    connection.execute(AddWeekStartsOnToMerchClaims.backfill_sql)

    assert_equal [ "2026-11-13", "2026-11-20", "2026-11-20" ], [ week_of(a), week_of(b), week_of(kept) ]
  end

  test "the backfill is safe to run twice" do
    boss = legacy_boss(Date.new(2026, 11, 13))
    id = claim(@user, boss)
    connection.execute(AddWeekStartsOnToMerchClaims.backfill_sql)
    connection.execute(AddWeekStartsOnToMerchClaims.backfill_sql)
    assert_equal "2026-11-13", week_of(id)
  end

  test "down and up again: claims keep their count, get their weeks, and the boss column stays but is no longer required" do
    migrate(:down)
    MerchClaim.reset_column_information
    assert_not_includes connection.columns(:merch_claims).map(&:name), "week_starts_on"
    assert_not connection.columns(:merch_claims).find { |column| column.name == "boss_id" }.null, "the old schema required a boss"

    first = legacy_boss(Date.new(2026, 11, 13))
    second = legacy_boss(Date.new(2026, 11, 20))
    a = connection.execute("INSERT INTO merch_claims (user_id, boss_id, item_key, item_name, status, claimed_at, created_at, updated_at) " \
                                "VALUES (#{@user.id}, #{first}, 'k', 'Item', 'requested', now(), now(), now()) RETURNING id").getvalue(0, 0).to_i
    b = connection.execute("INSERT INTO merch_claims (user_id, boss_id, item_key, item_name, status, claimed_at, created_at, updated_at) " \
                                "VALUES (#{@user.id}, #{second}, 'k', 'Item', 'requested', now(), now(), now()) RETURNING id").getvalue(0, 0).to_i

    migrate(:up)
    MerchClaim.reset_column_information

    assert_equal [ "2026-11-13", "2026-11-20" ], [ week_of(a), week_of(b) ]
    assert_equal 2, connection.select_value("SELECT COUNT(*) FROM merch_claims").to_i
    assert connection.columns(:merch_claims).find { |column| column.name == "boss_id" }.null, "the new code does not set it"
    assert connection.indexes(:merch_claims).any? { |index| index.columns == %w[user_id week_starts_on] && index.unique }
    assert_includes connection.check_constraints(:merch_claims).map(&:name), "merch_claims_week_friday_check"
  end

  test "a person can have one claim per week and the database refuses a week that is not a Friday" do
    boss = legacy_boss(Date.new(2026, 11, 13))
    claim(@user, boss, week: Date.new(2026, 11, 13))
    assert_raises(ActiveRecord::RecordNotUnique) { MerchClaim.transaction(requires_new: true) { claim(@user, boss, week: Date.new(2026, 11, 13)) } }
    assert_nothing_raised { claim(@other, boss, week: Date.new(2026, 11, 13)) }
    assert_raises(ActiveRecord::StatementInvalid) { MerchClaim.transaction(requires_new: true) { claim(@user, boss, week: Date.new(2026, 11, 14)) } }
  end

  test "a claim written by the new code has no boss, and down refuses to go back while one exists" do
    connection.execute("INSERT INTO merch_claims (user_id, week_starts_on, item_key, item_name, status, claimed_at, created_at, updated_at) " \
                       "VALUES (#{@user.id}, '2026-11-13', 'k', 'Item', 'requested', now(), now(), now())")
    assert_raises(ActiveRecord::IrreversibleMigration) { migrate(:down) }
  end

  test "up raises when a claim cannot be given a week" do
    migrate(:down)
    MerchClaim.reset_column_information
    # A claim on a boss with no first day (a chain boss): there is no week to map it to.
    chain_boss = connection.execute(
      "INSERT INTO bosses (name, hp, hp_per_hour_milli, number, spawned_at, created_at, updated_at) VALUES ('Chain', 500, 10000, 99, now(), now(), now()) RETURNING id"
    ).getvalue(0, 0).to_i
    connection.execute("INSERT INTO merch_claims (user_id, boss_id, item_key, item_name, status, claimed_at, created_at, updated_at) " \
                       "VALUES (#{@user.id}, #{chain_boss}, 'k', 'Item', 'requested', now(), now(), now())")
    assert_raises(RuntimeError) { MerchClaim.transaction(requires_new: true) { migrate(:up) } }
  end
end
