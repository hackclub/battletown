require "test_helper"
require_relative "../support/bosses_helper"
require Rails.root.join("db/migrate/20261202050000_add_week_starts_on_to_merch_claims")
require Rails.root.join("db/migrate/20261202050100_boss_chain")

# The boss chain migration (expand release) on data shaped like production on 2026-12-01. PostgreSQL DDL is transactional, so the test goes
# back to the OLD schema with `down`, builds the legacy state with raw SQL (the models describe the new schema), runs `up`, and everything
# rolls back when the test ends. The data steps are class-level SQL on the migration, checked on their own for idempotence.
class BossChainMigrationTest < ActiveSupport::TestCase
  include BossesHelper

  NOW = Time.utc(2026, 12, 1, 12)
  # Raw bytes in an INSERT (a real WebP of one flat colour, so the picture checks of the old table pass).
  Bytes = Struct.new(:data)

  setup do
    travel_to NOW
    @migration = BossChain.new
    @u1 = users(:onboarded)
    @u2 = users(:new_user)
    migrate(:down)
    reset_models
  end

  teardown do
    reset_models
    ActiveRecord::Base.connection_pool.connections.each(&:clear_cache!)
  end

  def migrate(direction) = ActiveRecord::Migration.suppress_messages { @migration.public_send(direction) }

  def reset_models = [ Boss, Ship, BossImage, BossName, MerchClaim ].each(&:reset_column_information)

  def connection = ActiveRecord::Base.connection

  def quote(value) = value.is_a?(Bytes) ? "decode('#{value.data.unpack1('H*')}', 'hex')" : connection.quote(value)

  def insert(table, row)
    columns = row.keys.map { |column| connection.quote_column_name(column) }.join(", ")
    # `execute`, not `select_value`: a read would be served from the query cache and a repeated INSERT would never reach the database.
    connection.execute("INSERT INTO #{table} (#{columns}) VALUES (#{row.values.map { |value| quote(value) }.join(', ')}) RETURNING id").getvalue(0, 0).to_i
  end

  def picture(color) = Bytes.new(solid(40, 20, color).webpsave_buffer)

  def art(color, alt)
    bytes = picture(color)
    { art_content: bytes, art_width: 40, art_height: 20, art_byte_size: bytes.data.bytesize, art_sha256: Digest::SHA256.hexdigest(bytes.data), art_alt: alt }
  end

  # A boss row of the weekly design (the schema `down` just restored).
  def legacy_boss(name, starts_on, **attrs)
    row = { name: name, art_key: "placeholder", starts_on: starts_on, ends_on: starts_on + 6, hp_seconds: 500 * 3600, created_at: NOW, updated_at: NOW }
    insert("bosses", row.merge(attrs))
  end

  def project_for(user)
    Project.new(user: user, name: "Legacy #{SecureRandom.hex(4)}", kind: "game", active: false).tap { |project| project.save!(validate: false) }
  end

  def legacy_ship(user, submitted_at, status: "submitted", coded: 3600, approved: nil)
    project = project_for(user)
    day = (submitted_at || NOW).to_date
    row = { user_id: user.id, project_id: project.id, status: status, description: "Hit it.", repo_url: "https://github.com/octo/legacy", coded_seconds: coded,
            window_start_date: day, window_end_date: day, daily_seconds: { day.iso8601 => coded }.to_json, created_at: NOW, updated_at: NOW }
    row[:submitted_at] = submitted_at unless status == "draft"
    row.merge!(approved_seconds: approved || coded, reviewed_at: submitted_at) if status == "approved"
    row.merge!(rejection_reason: "Not yet", reviewed_at: submitted_at) if status == "rejected"
    insert("ships", row)
  end

  # Production on the day of the deploy. `waiting: true` makes the boss of this week the one that fell and is waiting for its week to end;
  # otherwise it is the live, undefeated boss. Returns every id and instant the assertions need.
  def build_legacy(waiting: false)
    ids = {}
    ids[:a] = legacy_boss("The Cursed Compiler", Date.new(2026, 11, 13), **art([ 200, 0, 0 ], "A one"))
    b_defeat = Time.utc(2026, 11, 24, 14)
    b_closed = Time.utc(2026, 11, 24, 15)
    ids[:b] = legacy_boss("Lord Merge Conflict", Date.new(2026, 11, 20), defeated_at: b_defeat, closed_at: b_closed, **art([ 200, 0, 0 ], "A different alt, same picture"))
    c_attrs = { spawned_at: b_closed }
    c_attrs.merge!(defeated_at: Time.utc(2026, 11, 30, 8), closed_at: Time.utc(2026, 12, 4)) if waiting
    ids[:c] = legacy_boss("Wobblin' Gobblin", Date.new(2026, 11, 27), **c_attrs)
    ids[:f] = legacy_boss("Boss 9", Date.new(2026, 12, 4), **art([ 0, 200, 0 ], "A queued one"))
    ids[:g] = legacy_boss("Gargantua", Date.new(2026, 12, 11), **art([ 0, 0, 200 ], "Another queued one"))

    ships = {}
    ships[:a_inside] = legacy_ship(@u1, Time.utc(2026, 11, 15, 12))
    ships[:a_first_instant] = legacy_ship(@u2, Time.utc(2026, 11, 13))
    ships[:a_last_instant] = legacy_ship(@u1, Time.utc(2026, 11, 19, 23, 59, 59, 999_999))
    ships[:b_first_instant] = legacy_ship(@u2, Time.utc(2026, 11, 20)) # AT A's end: belongs to B
    ships[:b_inside] = legacy_ship(@u1, Time.utc(2026, 11, 22, 9), coded: 7200)
    ships[:b_after_defeat] = legacy_ship(@u2, Time.utc(2026, 11, 24, 14, 30)) # after B's defeat, before its closed_at: counts for B
    ships[:b_last_instant] = legacy_ship(@u1, Time.utc(2026, 11, 24, 14, 59, 59, 999_999))
    ships[:c_first_instant] = legacy_ship(@u2, b_closed) # AT B's closed_at: belongs to C
    ships[:c_inside] = legacy_ship(@u1, Time.utc(2026, 11, 28, 10), coded: 5400)
    ships[:c_approved] = legacy_ship(@u2, Time.utc(2026, 11, 29, 10), status: "approved", coded: 3600, approved: 1800)
    ships[:c_after_deploy] = legacy_ship(@u1, Time.utc(2026, 12, 1, 13))
    ships[:a_rejected] = legacy_ship(@u1, Time.utc(2026, 11, 16, 8), status: "rejected")
    ships[:b_withdrawn] = legacy_ship(@u2, Time.utc(2026, 11, 21, 8), status: "withdrawn")
    ships[:draft] = legacy_ship(@u1, nil, status: "draft")
    ships[:orphan] = legacy_ship(@u1, Time.utc(2026, 11, 10, 9))
    { boss: ids, ship: ships }
  end

  def ship_boss_ids(legacy) = legacy[:ship].transform_values { |id| connection.select_value("SELECT boss_id FROM ships WHERE id = #{id}")&.to_i }

  # What the old code answered for a boss: the seconds on submitted or approved ships inside its OLD window (the oracle).
  def old_damage(boss_id, user: nil)
    connection.select_value(<<~SQL).to_i
      SELECT COALESCE(SUM(COALESCE(ships.approved_seconds, ships.coded_seconds)), 0)
      FROM ships JOIN bosses ON bosses.id = #{boss_id}
      WHERE ships.status IN ('submitted', 'approved') #{"AND ships.user_id = #{user.id}" if user}
        AND ships.submitted_at >= COALESCE(bosses.spawned_at, bosses.starts_on::timestamp)
        AND ships.submitted_at < COALESCE(bosses.closed_at, (bosses.ends_on + 1)::timestamp)
    SQL
  end

  # What the chain answers: the multiplied seconds on the boss's own counting ships.
  def new_damage(boss_id, user: nil)
    connection.select_value(<<~SQL).to_i
      SELECT COALESCE(FLOOR(SUM(COALESCE(approved_seconds, coded_seconds) * damage_multiplier_milli / 1000.0)), 0)
      FROM ships WHERE boss_id = #{boss_id} AND status IN ('submitted', 'approved') #{"AND user_id = #{user.id}" if user}
    SQL
  end

  def snapshot
    [ connection.select_rows("SELECT id, name, hp, hp_per_hour_milli, number, spawned_at, ended_at, boss_image_id FROM bosses ORDER BY id"),
      connection.select_rows("SELECT id, boss_id FROM ships ORDER BY id"),
      connection.select_rows("SELECT id, sha256, alt, enabled FROM boss_images ORDER BY id"),
      connection.select_rows("SELECT id, name FROM boss_names ORDER BY id") ]
  end

  def run_data_steps
    now = Time.current
    [ BossChain.backfill_ships_sql, BossChain.convert_health_sql, BossChain.number_bosses_sql, BossChain.harvest_images_sql, BossChain.harvest_names_sql,
      BossChain.point_at_images_sql, BossChain.set_spawned_at_sql(now), BossChain.set_ended_at_sql(now), BossChain.delete_queued_sql(now) ].each { |sql| connection.execute(sql) }
  end

  test "the old schema really is restored by down, so the legacy state below is the production shape" do
    assert_includes connection.columns(:bosses).map(&:name), "starts_on"
    assert_not_includes connection.columns(:bosses).map(&:name), "ended_at"
    assert_not_includes connection.columns(:ships).map(&:name), "boss_id"
    assert_not connection.table_exists?(:boss_images)
    assert_includes connection.exclusion_constraints(:bosses).map(&:name), "bosses_windows_no_overlap"
  end

  test "up keeps every legacy number: each boss's damage, per boss and per person, is exactly what the old windows said" do
    legacy = build_legacy
    migrate(:up)

    ids = legacy[:boss]
    survivors = ids.values_at(:a, :b, :c)
    survivors.each do |boss_id|
      assert_equal old_damage(boss_id), new_damage(boss_id), "boss #{boss_id}"
      [ @u1, @u2 ].each { |user| assert_equal old_damage(boss_id, user: user), new_damage(boss_id, user: user), "boss #{boss_id} user #{user.id}" }
    end
    # The numbers themselves, so the oracle cannot be wrong in the same way: A 3 ships (3 x 1h), B 4 (1h + 2h + 1h + 1h), C 4 (1h + 1.5h + 0.5h + 1h).
    assert_equal [ 3 * 3600, 5 * 3600, 4 * 3600 ], survivors.map { |boss_id| new_damage(boss_id) }
    assert_equal 1000, connection.select_value("SELECT MIN(damage_multiplier_milli) FROM ships").to_i
    assert_equal 1000, connection.select_value("SELECT MAX(damage_multiplier_milli) FROM ships").to_i, "every legacy ship is x1.0"
  end

  test "up attaches each ship to the right boss: the boundaries belong to exactly one, whatever the status, and orphans stay empty" do
    legacy = build_legacy
    migrate(:up)

    b = ship_boss_ids(legacy)
    ids = legacy[:boss]
    assert_equal({ a_inside: ids[:a], a_first_instant: ids[:a], a_last_instant: ids[:a], a_rejected: ids[:a],
                   b_first_instant: ids[:b], b_inside: ids[:b], b_after_defeat: ids[:b], b_last_instant: ids[:b], b_withdrawn: ids[:b],
                   c_first_instant: ids[:c], c_inside: ids[:c], c_approved: ids[:c], c_after_deploy: ids[:c] },
                 b.except(:draft, :orphan))
    assert_nil b[:draft], "a draft has no submit instant, so no boss"
    assert_nil b[:orphan], "a ship in no window stays NULL (it still counts in all-time hours)"
    assert_equal 2, connection.select_value("SELECT COUNT(*) FROM ships WHERE boss_id IS NULL").to_i
  end

  test "up converts health, numbers the bosses in the order they spawned, and keeps ids" do
    legacy = build_legacy
    migrate(:up)

    ids = legacy[:boss]
    rows = Boss.unscoped.order(:number).to_a
    assert_equal [ ids[:a], ids[:b], ids[:c] ], rows.map(&:id), "ids unchanged"
    assert_equal [ 1, 2, 3 ], rows.map(&:number)
    assert_equal [ 500, 500, 500 ], rows.map(&:hp)
    assert_equal [ 1000, 1000, 1000 ], rows.map(&:hp_per_hour_milli)
    assert_equal [ "The Cursed Compiler", "Lord Merge Conflict", "Wobblin' Gobblin" ], rows.map(&:name)
    assert_equal [ Time.utc(2026, 11, 13), Time.utc(2026, 11, 20), Time.utc(2026, 11, 24, 15) ], rows.map { |row| row.spawned_at.utc }
  end

  test "up gives every boss that is over an end, the successor's spawn instant for a defeated one, and leaves exactly the live boss open" do
    legacy = build_legacy
    migrate(:up)

    ids = legacy[:boss]
    ended = Boss.where(id: ids.values_at(:a, :b, :c)).index_by(&:id).transform_values { |boss| boss.ended_at&.utc }
    assert_equal Time.utc(2026, 11, 20), ended[ids[:a]], "A escaped: it ended with its week"
    assert_equal Time.utc(2026, 11, 24, 15), ended[ids[:b]], "B ended where its successor spawned"
    assert_nil ended[ids[:c]], "C is the live boss"
    assert_equal [ ids[:c] ], Boss.live.pluck(:id), "exactly one row has no end"
    assert_equal ended[ids[:b]], Boss.find(ids[:c]).spawned_at.utc, "the predecessor's end is the successor's spawn"
    assert_equal 0, connection.select_value("SELECT COUNT(*) FROM bosses WHERE ended_at < spawned_at").to_i
    assert_equal Time.utc(2026, 11, 24, 14), Boss.find(ids[:b]).defeated_at.utc, "defeats are untouched"
    assert_nil Boss.find(ids[:a]).defeated_at
  end

  test "a defeated boss still waiting for its week to end is ended now, so nothing is live until the chain starts" do
    legacy = build_legacy(waiting: true)
    migrate(:up)

    c = Boss.find(legacy[:boss][:c])
    assert_equal NOW, c.ended_at.utc
    assert_equal Time.utc(2026, 11, 30, 8), c.defeated_at.utc
    assert_empty Boss.live, "the first chain boss is created by the cutover, not by the migration"
    assert_operator c.ended_at, :>=, c.spawned_at
  end

  test "the database refuses a second live boss and a defeat without an end once the migration has run" do
    legacy = build_legacy
    migrate(:up)

    other = Boss.where.not(id: legacy[:boss][:c]).first
    assert_raises(ActiveRecord::RecordNotUnique) { Boss.transaction(requires_new: true) { Boss.connection.execute("UPDATE bosses SET ended_at = NULL WHERE id = #{other.id}") } }
    assert_raises(ActiveRecord::StatementInvalid) do
      Boss.transaction(requires_new: true) { Boss.connection.execute("UPDATE bosses SET defeated_at = now(), ended_at = NULL WHERE id = #{legacy[:boss][:c]}") }
    end
    assert_equal [ 1, 2, 3 ], Boss.order(:number).pluck(:number)
    assert_raises(ActiveRecord::RecordNotUnique) { Boss.transaction(requires_new: true) { Boss.connection.execute("UPDATE bosses SET number = 1 WHERE number = 2") } }
  end

  test "up deletes the queued bosses but keeps their pictures and names for the pools; the placeholder name is not imported" do
    legacy = build_legacy
    migrate(:up)

    ids = legacy[:boss]
    assert_not Boss.exists?(ids[:f])
    assert_not Boss.exists?(ids[:g])
    assert_equal 3, Boss.count
    images = BossImage.order(:id).to_a
    assert_equal 3, images.size, "one picture per distinct picture: A and B share one, F and G have their own"
    assert images.all?(&:enabled?)
    assert_equal 3, images.map(&:sha256).uniq.size
    assert_equal [ "A one", "A queued one", "Another queued one" ].sort, images.map(&:alt).sort, "the first boss's alt wins for a shared picture"
    assert_equal Boss.find(ids[:a]).boss_image_id, Boss.find(ids[:b]).boss_image_id, "A and B point at the same library picture"
    assert_nil Boss.find(ids[:c]).boss_image_id, "C used the built-in art"
    assert_equal [ "Gargantua", "Lord Merge Conflict", "The Cursed Compiler", "Wobblin' Gobblin" ], BossName.order(:name).pluck(:name)
    assert_not_includes BossName.pluck(:name), "Boss 9"
  end

  test "the harvested pictures are the same bytes the bosses had" do
    legacy = build_legacy
    original = connection.select_value("SELECT encode(art_content, 'hex') FROM bosses WHERE id = #{legacy[:boss][:a]}")
    migrate(:up)

    image = Boss.find(legacy[:boss][:a]).boss_image
    assert_equal original, connection.select_value("SELECT encode(content, 'hex') FROM boss_images WHERE id = #{image.id}")
    assert_equal [ 40, 20 ], [ image.width, image.height ]
    assert_equal original.length / 2, image.byte_size
  end

  test "a past boss keeps its name and picture, and the analytics boss_id still resolves" do
    legacy = build_legacy
    event = insert("analytics_events", { name: "boss_hit", props: { boss_id: legacy[:boss][:a] }.to_json, occurred_at: NOW })
    migrate(:up)

    assert_equal legacy[:boss][:a], connection.select_value("SELECT (props->>'boss_id')::bigint FROM analytics_events WHERE id = #{event}").to_i
    assert Boss.exists?(legacy[:boss][:a])
    assert_equal "The Cursed Compiler", Boss.find(legacy[:boss][:a]).name
    assert_equal "A one", Boss.find(legacy[:boss][:a]).art_alt_text
  end

  test "quests are untouched" do
    build_legacy
    [ "2026-11-13", "2026-11-20", "2026-11-27", "2026-12-04" ].each do |day|
      insert("quests", { starts_on: Date.iso8601(day), ends_on: Date.iso8601(day) + 6, goal_key: "add_project", goal_params: "{}", reward_coins: 15, created_at: NOW, updated_at: NOW })
    end
    before = connection.select_rows("SELECT * FROM quests ORDER BY id")
    migrate(:up)
    assert_equal before, connection.select_rows("SELECT * FROM quests ORDER BY id")
  end

  test "merch claims keep their count and every claim's week is its boss's first day" do
    legacy = build_legacy
    claims = { a: [ @u1, legacy[:boss][:a] ], b: [ @u1, legacy[:boss][:b] ], c: [ @u2, legacy[:boss][:c] ] }.transform_values do |(user, boss_id)|
      insert("merch_claims", { user_id: user.id, boss_id: boss_id, item_key: "week_item", item_name: "Item", status: "requested", claimed_at: NOW, created_at: NOW, updated_at: NOW })
    end
    connection.execute(AddWeekStartsOnToMerchClaims.backfill_sql) # what the first migration of the release did

    migrate(:up)

    assert_equal 3, connection.select_value("SELECT COUNT(*) FROM merch_claims").to_i
    weeks = claims.transform_values { |id| Date.iso8601(connection.select_value("SELECT week_starts_on FROM merch_claims WHERE id = #{id}").to_s) }
    assert_equal({ a: Date.new(2026, 11, 13), b: Date.new(2026, 11, 20), c: Date.new(2026, 11, 27) }, weeks)
    assert_equal 0, connection.select_value("SELECT COUNT(*) FROM merch_claims WHERE week_starts_on IS NULL").to_i
    assert_equal 3, connection.select_value("SELECT COUNT(*) FROM merch_claims m JOIN bosses b ON b.id = m.boss_id").to_i, "the claims' bosses were not deleted (the FK cascades)"
    assert connection.indexes(:merch_claims).any? { |index| index.columns == %w[user_id week_starts_on] && index.unique }
  end

  test "a queued boss that has a merch claim makes the migration raise and change nothing" do
    legacy = build_legacy
    insert("merch_claims", { user_id: @u1.id, boss_id: legacy[:boss][:f], item_key: "week_item", item_name: "Item", status: "requested", claimed_at: NOW, created_at: NOW, updated_at: NOW })
    connection.execute(AddWeekStartsOnToMerchClaims.backfill_sql)

    error = assert_raises(RuntimeError) { Boss.transaction(requires_new: true) { migrate(:up) } }
    assert_match(/refusing to delete anything/, error.message)
    reset_models
    assert_not_includes connection.columns(:bosses).map(&:name), "ended_at", "the whole migration rolled back"
    assert_equal 5, connection.select_value("SELECT COUNT(*) FROM bosses").to_i
    assert_equal 1, connection.select_value("SELECT COUNT(*) FROM merch_claims").to_i
  end

  test "a merch claim with no week (written by an old pod after the first migration) makes the migration raise until it is filled" do
    legacy = build_legacy
    insert("merch_claims", { user_id: @u1.id, boss_id: legacy[:boss][:a], item_key: "week_item", item_name: "Item", status: "requested", claimed_at: NOW, created_at: NOW, updated_at: NOW })

    assert_raises(RuntimeError) { Boss.transaction(requires_new: true) { migrate(:up) } }
    reset_models

    connection.execute(AddWeekStartsOnToMerchClaims.backfill_sql)
    assert_nothing_raised { migrate(:up) }
  end

  test "every data step is safe to run twice: the second pass changes nothing" do
    build_legacy
    migrate(:up)
    reset_models
    before = snapshot
    run_data_steps
    assert_equal before, snapshot
    run_data_steps
    assert_equal before, snapshot
  end

  test "the ship backfill is also what the cutover re-runs: it picks up ships that old pods submitted and leaves attached ones alone" do
    legacy = build_legacy
    migrate(:up)
    late = legacy_ship_after_up(Time.utc(2026, 11, 29, 9))
    assert_nil connection.select_value("SELECT boss_id FROM ships WHERE id = #{late}")

    connection.execute(BossChain.backfill_ships_sql)

    assert_equal legacy[:boss][:c], connection.select_value("SELECT boss_id FROM ships WHERE id = #{late}").to_i
    assert_equal legacy[:boss][:a], ship_boss_ids(legacy)[:a_inside]
  end

  test "down after up restores the weekly constraints when no chain boss exists, and up works again afterwards" do
    build_legacy
    migrate(:up)
    migrate(:down)
    reset_models

    assert_not_includes connection.columns(:bosses).map(&:name), "ended_at"
    assert_not connection.table_exists?(:boss_images)
    assert_includes connection.exclusion_constraints(:bosses).map(&:name), "bosses_no_overlap"
    assert_not connection.columns(:bosses).find { |column| column.name == "starts_on" }.null
    assert_equal 3, connection.select_value("SELECT COUNT(*) FROM bosses").to_i, "the queued bosses are the only loss, as documented"

    migrate(:up)
    reset_models
    assert_equal [ 1, 2, 3 ], Boss.order(:number).pluck(:number)
  end

  test "down refuses while a chain boss exists (it has no week to go back to)" do
    build_legacy
    migrate(:up)
    Boss.where(ended_at: nil).update_all(ended_at: NOW)
    Boss.create!(name: "Chain boss", hp: 500, hp_per_hour_milli: 10_000, number: 4, spawned_at: NOW)

    assert_raises(ActiveRecord::IrreversibleMigration) { migrate(:down) }
    assert Boss.exists?(number: 4)
  end

  test "the new tables hold no person and the new bosses and library work on the migrated table" do
    legacy = build_legacy
    migrate(:up)
    reset_models

    Boss.where(ended_at: nil).update_all(defeated_at: NOW, ended_at: NOW)
    successor = Boss.create!(name: "Next", hp: 500, hp_per_hour_milli: 10_000, number: Boss.maximum(:number) + 1, spawned_at: NOW, boss_image: BossImage.first)
    assert_predicate successor, :live?
    assert_equal [ successor.id ], Boss.live.pluck(:id)
    assert_equal 4, Boss.count
    assert_equal legacy[:boss][:c], Boss.find_by(number: 3).id
    assert_empty %w[boss_images boss_names boss_settings week_activities].flat_map { |table| connection.columns(table).map(&:name) }.grep(/user|email/)
  end

  # A ship the OLD code submitted while the new schema was live: no boss, a submit instant inside C's old window.
  def legacy_ship_after_up(at)
    project = project_for(@u2)
    day = at.to_date
    insert("ships", { user_id: @u2.id, project_id: project.id, status: "submitted", description: "Old pod", repo_url: "https://github.com/octo/legacy", coded_seconds: 3600,
                      window_start_date: day, window_end_date: day, daily_seconds: { day.iso8601 => 3600 }.to_json, submitted_at: at, created_at: NOW, updated_at: NOW })
  end
end
