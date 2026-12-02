# The boss chain, release 1 of 2 (expand). There is no weekly boss any more: exactly one boss is live at a time (the row whose `ended_at` is
# NULL) and when it is defeated its successor appears in the same transaction. Every shipped ship is stamped with the boss it hit and the
# damage multiplier it got, boss pictures and names are managed on the admin dash, and a boss is a name, a picture, HP and a base rate (HP per
# shipped hour) copied from the settings when it spawns.
#
# Production runs `db:prepare` when a container boots, so old pods keep serving against the new schema during a rollout, and the old model
# selects `column_names - ["art_content"]`. Nothing is dropped here: the old columns (starts_on, ends_on, closed_at, hp_seconds, art_key, art_*)
# stay, the ones that were NOT NULL are relaxed, and the second release removes them. The unique and exclusion constraints on the old windows
# go now, because an exclusion over NULL bounds is an unbounded range that would refuse every chain boss.
#
# The data steps are plain SQL (no models) kept in class-level methods so each one is tested on its own, and each is safe to run twice.
# The order matters: ships are attached to a boss by the OLD windows BEFORE any window is changed, and queued bosses (never started) are only
# deleted after their pictures and names were harvested. Started and defeated bosses are never deleted: they are the history, the slain
# counts, the analytics `boss_id` and the merch claims (merch_claims.boss_id cascades).
class BossChain < ActiveRecord::Migration[8.1]
  OLD_CHECKS = {
    "bosses_dates_check" => "ends_on >= starts_on",
    "bosses_window_check" => "COALESCE(spawned_at, starts_on::timestamp) < COALESCE(closed_at, (ends_on + 1)::timestamp)",
    "bosses_spawned_early_check" => "spawned_at IS NULL OR spawned_at <= starts_on::timestamp",
    "bosses_closed_check" => "closed_at IS NULL OR (defeated_at IS NOT NULL AND closed_at >= defeated_at AND closed_at <= (ends_on + 1)::timestamp)",
    "bosses_hp_seconds_check" => "hp_seconds BETWEEN 1 AND 360000000",
    "bosses_art_key_check" => "art_key ~ '^[a-z0-9_-]{1,40}$'"
  }.freeze
  NO_OVERLAP = "daterange(starts_on, ends_on, '[]') WITH &&".freeze
  WINDOWS_NO_OVERLAP = "tsrange(COALESCE(spawned_at, starts_on::timestamp), COALESCE(closed_at, (ends_on + 1)::timestamp), '[)') WITH &&".freeze
  OLD_NOT_NULL = %i[starts_on ends_on hp_seconds art_key].freeze

  # A boss that was scheduled and has not started: never spawned early, never defeated, its first day is still ahead.
  QUEUED = "bosses.spawned_at IS NULL AND bosses.defeated_at IS NULL AND bosses.starts_on::timestamp > :now".freeze

  # A ship belongs to the boss whose OLD window held its submit instant, whatever the ship's status (a withdrawn ship keeps its boss for
  # history). bosses_windows_no_overlap still guarantees at most one boss per ship. A ship in no window (an orphan) stays NULL.
  BACKFILL_SHIPS = <<~SQL.squish.freeze
    UPDATE ships SET boss_id = bosses.id
    FROM bosses
    WHERE bosses.starts_on IS NOT NULL AND ships.submitted_at IS NOT NULL AND ships.boss_id IS NULL
      AND ships.submitted_at >= COALESCE(bosses.spawned_at, bosses.starts_on::timestamp)
      AND ships.submitted_at < COALESCE(bosses.closed_at, (bosses.ends_on + 1)::timestamp)
  SQL

  # 500 hours of health is 500 HP at 1 HP per hour, so every old boss keeps exactly its old numbers (the multiplier of old ships is x1).
  CONVERT_HEALTH = <<~SQL.squish.freeze
    UPDATE bosses SET hp = GREATEST(1, ROUND(hp_seconds / 3600.0))::integer, hp_per_hour_milli = 1000
    WHERE hp IS NULL AND hp_seconds IS NOT NULL
  SQL

  NUMBER_BOSSES = <<~SQL.squish.freeze
    UPDATE bosses SET number = ranked.position
    FROM (SELECT id, ROW_NUMBER() OVER (ORDER BY COALESCE(spawned_at, starts_on::timestamp), id) AS position FROM bosses WHERE starts_on IS NOT NULL) ranked
    WHERE bosses.id = ranked.id AND bosses.number IS NULL
  SQL

  # One library picture per distinct stored picture (the same bytes twice is one row), with the alt text of the first boss that had it.
  HARVEST_IMAGES = <<~SQL.squish.freeze
    INSERT INTO boss_images (content, width, height, byte_size, sha256, alt, enabled, lock_version, created_at, updated_at)
    SELECT DISTINCT ON (art_sha256) art_content, art_width, art_height, art_byte_size, art_sha256,
           COALESCE(NULLIF(btrim(art_alt), ''), 'A boss'), true, 0, now(), now()
    FROM bosses
    WHERE art_sha256 IS NOT NULL
    ORDER BY art_sha256, COALESCE(spawned_at, starts_on::timestamp), id
    ON CONFLICT (sha256) DO NOTHING
  SQL

  POINT_AT_IMAGES = <<~SQL.squish.freeze
    UPDATE bosses SET boss_image_id = boss_images.id
    FROM boss_images
    WHERE bosses.art_sha256 = boss_images.sha256 AND bosses.boss_image_id IS NULL
  SQL

  # Every name a boss had becomes a name in the list, except the placeholder ones ("Boss 9"): staff own the list from here.
  HARVEST_NAMES = <<~SQL.squish.freeze
    INSERT INTO boss_names (name, created_at, updated_at)
    SELECT DISTINCT ON (lower(name)) name, now(), now()
    FROM bosses
    WHERE starts_on IS NOT NULL AND name !~* '^Boss [0-9]+$'
    ORDER BY lower(name), COALESCE(spawned_at, starts_on::timestamp), id
    ON CONFLICT DO NOTHING
  SQL

  SET_SPAWNED_AT = <<~SQL.squish.freeze
    UPDATE bosses SET spawned_at = starts_on::timestamp
    WHERE spawned_at IS NULL AND starts_on IS NOT NULL AND NOT (#{QUEUED})
  SQL

  # Everything that is over, or defeated and merely waiting for its week to end, ends now at the latest. The ONE boss that is live at
  # deploy (started, not defeated, not closed, window still open) keeps ended_at NULL. Window ends were truncated only after the ships
  # were attached, so no number moves.
  SET_ENDED_AT = <<~SQL.squish.freeze
    UPDATE bosses SET ended_at = LEAST(COALESCE(closed_at, (ends_on + 1)::timestamp), :now)
    WHERE ended_at IS NULL AND starts_on IS NOT NULL AND NOT (#{QUEUED})
      AND (defeated_at IS NOT NULL OR closed_at IS NOT NULL OR (ends_on + 1)::timestamp <= :now)
  SQL

  DELETE_QUEUED = "DELETE FROM bosses WHERE #{QUEUED}".freeze

  class << self
    def backfill_ships_sql = BACKFILL_SHIPS
    def convert_health_sql = CONVERT_HEALTH
    def number_bosses_sql = NUMBER_BOSSES
    def harvest_images_sql = HARVEST_IMAGES
    def point_at_images_sql = POINT_AT_IMAGES
    def harvest_names_sql = HARVEST_NAMES
    def set_spawned_at_sql(now) = bind(SET_SPAWNED_AT, now)
    def set_ended_at_sql(now) = bind(SET_ENDED_AT, now)
    def delete_queued_sql(now) = bind(DELETE_QUEUED, now)
    def queued_ids_sql(now) = bind("SELECT id FROM bosses WHERE #{QUEUED}", now)

    # Refuses to delete queued bosses that anything points at (merch claims and ships would be lost or blocked), or when a claim has no week.
    def guard_queued_deletion_sql(now)
      bind("SELECT (SELECT COUNT(*) FROM merch_claims WHERE boss_id IN (#{queued_ids_sql(now)})) + " \
           "(SELECT COUNT(*) FROM ships WHERE boss_id IN (#{queued_ids_sql(now)})) + " \
           "(SELECT COUNT(*) FROM merch_claims WHERE boss_id IS NOT NULL AND week_starts_on IS NULL)", now)
    end

    private

    def bind(sql, now) = ActiveRecord::Base.sanitize_sql_array([ sql, { now: now.utc } ])
  end

  def up
    create_tables
    add_columns
    now = Time.current

    execute self.class.backfill_ships_sql
    execute self.class.convert_health_sql
    execute self.class.number_bosses_sql
    execute self.class.harvest_images_sql
    execute self.class.harvest_names_sql
    execute self.class.point_at_images_sql
    execute self.class.set_spawned_at_sql(now)
    execute self.class.set_ended_at_sql(now)
    blocked = select_value(self.class.guard_queued_deletion_sql(now)).to_i
    raise "#{blocked} merch claims or ships point at queued bosses or have no week; refusing to delete anything" if blocked.positive?

    execute self.class.delete_queued_sql(now)

    drop_old_constraints
    add_new_constraints
  end

  def down
    if select_value("SELECT COUNT(*) FROM bosses WHERE starts_on IS NULL").to_i.positive?
      raise ActiveRecord::IrreversibleMigration, "chain bosses exist (no week): remove them by hand first; see the runbook"
    end

    remove_index :bosses, name: "bosses_one_live"
    remove_check_constraint :bosses, name: "bosses_hp_range_check"
    remove_check_constraint :bosses, name: "bosses_hp_per_hour_range_check"
    remove_check_constraint :bosses, name: "bosses_ended_after_spawned_check"
    remove_check_constraint :bosses, name: "bosses_defeat_ends_check"
    remove_foreign_key :ships, :bosses
    remove_foreign_key :bosses, :boss_images

    OLD_CHECKS.each { |name, expression| add_check_constraint :bosses, expression, name: name }
    add_exclusion_constraint :bosses, NO_OVERLAP, using: :gist, name: "bosses_no_overlap"
    add_exclusion_constraint :bosses, WINDOWS_NO_OVERLAP, using: :gist, name: "bosses_windows_no_overlap"
    OLD_NOT_NULL.each { |column| change_column_null :bosses, column, false }

    remove_check_constraint :ships, name: "ships_damage_multiplier_check"
    remove_columns :ships, :boss_id, :damage_multiplier_milli
    remove_columns :bosses, :hp, :hp_per_hour_milli, :number, :ended_at, :boss_image_id
    drop_table :week_activities
    drop_table :boss_settings
    drop_table :boss_names
    drop_table :boss_images
  end

  private

  def create_tables
    create_table :boss_images do |t|
      t.binary :content, null: false
      t.integer :width, null: false
      t.integer :height, null: false
      t.integer :byte_size, null: false
      t.string :sha256, limit: 64, null: false
      t.string :alt, limit: 200
      t.boolean :enabled, null: false, default: true
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_index :boss_images, :sha256, unique: true
    # The same shape rules as the old boss pictures: a real WebP (RIFF....WEBP), no bigger than ship screenshots may be.
    add_check_constraint :boss_images,
                         "width > 0 AND height > 0 AND byte_size BETWEEN 1 AND 5000000 AND octet_length(content) = byte_size AND sha256 ~ '^[0-9a-f]{64}$' AND " \
                         "substring(content from 1 for 4) = '\\x52494646'::bytea AND substring(content from 9 for 4) = '\\x57454250'::bytea",
                         name: "boss_images_content_check"
    add_check_constraint :boss_images, "alt IS NULL OR char_length(alt) <= 200", name: "boss_images_alt_check"
    # A picture in the pool always has a description (the model fills in a generic one when none is given).
    add_check_constraint :boss_images, "NOT enabled OR COALESCE(char_length(btrim(alt)), 0) >= 1", name: "boss_images_enabled_alt_check"

    create_table :boss_names do |t|
      t.string :name, limit: 60, null: false
      t.timestamps
    end
    add_index :boss_names, "lower(name)", unique: true, name: "index_boss_names_on_lower_name"
    add_check_constraint :boss_names, "char_length(btrim(name)) BETWEEN 1 AND 60", name: "boss_names_name_check"

    # One row (id 1): what the NEXT boss gets. Read at spawn without a lock, so a spawn never waits on an admin edit.
    create_table :boss_settings do |t|
      t.integer :next_hp, null: false
      t.integer :next_hp_per_hour_milli, null: false
      t.datetime :names_seeded_at
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_check_constraint :boss_settings, "id = 1", name: "boss_settings_singleton_check"
    add_check_constraint :boss_settings, "next_hp BETWEEN 1 AND 100000", name: "boss_settings_next_hp_check"
    add_check_constraint :boss_settings, "next_hp_per_hour_milli BETWEEN 100 AND 1000000", name: "boss_settings_next_rate_check"

    # The shipped seconds of one calendar week, frozen the first time anything needs it (Bosses::WeekActivity), so every ship of a week
    # gets the same multiplier even if hours are approved down later. An aggregate: no person in it.
    create_table :week_activities, primary_key: :week_starts_on, id: :date do |t|
      t.bigint :shipped_seconds, null: false
      t.datetime :created_at, null: false
    end
    add_check_constraint :week_activities, "EXTRACT(DOW FROM week_starts_on) = 5 AND shipped_seconds >= 0", name: "week_activities_check"
  end

  def add_columns
    change_table :bosses, bulk: true do |t|
      t.integer :hp
      t.integer :hp_per_hour_milli
      t.integer :number
      t.datetime :ended_at
      t.bigint :boss_image_id
    end
    change_table :ships, bulk: true do |t|
      t.bigint :boss_id
      # x1.0 for every old ship, which is exactly how they were counted. A constant default, so adding it rewrites nothing.
      t.integer :damage_multiplier_milli, null: false, default: 1000
    end
    # The most a ship can get is the biggest base a boss can have times the biggest bonus game.yml accepts (x101), so the cap is 101_000_000.
    add_check_constraint :ships, "damage_multiplier_milli BETWEEN 1 AND 101000000", name: "ships_damage_multiplier_check"
  end

  def drop_old_constraints
    remove_exclusion_constraint :bosses, name: "bosses_no_overlap"
    remove_exclusion_constraint :bosses, name: "bosses_windows_no_overlap"
    OLD_CHECKS.each_key { |name| remove_check_constraint :bosses, name: name }
    OLD_NOT_NULL.each { |column| change_column_null :bosses, column, true }
  end

  def add_new_constraints
    change_column_null :bosses, :hp, false
    change_column_null :bosses, :hp_per_hour_milli, false
    change_column_null :bosses, :number, false
    add_check_constraint :bosses, "hp BETWEEN 1 AND 100000", name: "bosses_hp_range_check"
    add_check_constraint :bosses, "hp_per_hour_milli BETWEEN 100 AND 1000000", name: "bosses_hp_per_hour_range_check"
    add_check_constraint :bosses, "ended_at IS NULL OR spawned_at IS NULL OR ended_at >= spawned_at", name: "bosses_ended_after_spawned_check"
    add_check_constraint :bosses, "defeated_at IS NULL OR ended_at IS NOT NULL", name: "bosses_defeat_ends_check"
    add_index :bosses, :number, unique: true
    add_index :bosses, :boss_image_id
    # The database itself refuses a second live boss: the last line of defence for "exactly one successor".
    add_index :bosses, "(true)", unique: true, where: "ended_at IS NULL", name: "bosses_one_live"
    add_foreign_key :bosses, :boss_images, on_delete: :restrict
    # Never CASCADE: a user's data cascades to their ships, a boss must not.
    add_foreign_key :ships, :bosses, on_delete: :restrict
  end
end
