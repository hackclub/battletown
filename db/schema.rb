# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_23_120000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "active_quests", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "quest_id", null: false
    t.datetime "created_at", null: false
    t.index ["quest_id"], name: "index_active_quests_on_quest_id"
    t.index ["user_id", "quest_id"], name: "index_active_quests_on_user_id_and_quest_id", unique: true
    t.index ["user_id"], name: "index_active_quests_on_user_id"
  end

  create_table "address_offers", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "draft_key", limit: 100, null: false
    t.text "payload", null: false
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "index_address_offers_on_expires_at"
    t.index ["user_id", "draft_key"], name: "index_address_offers_on_user_id_and_draft_key", unique: true
    t.check_constraint "char_length(draft_key::text) >= 1 AND char_length(draft_key::text) <= 100", name: "address_offers_draft_key_check"
  end

  create_table "admin_audit_events", force: :cascade do |t|
    t.bigint "actor_id"
    t.string "action", limit: 60, null: false
    t.string "subject_type", limit: 60, null: false
    t.bigint "subject_id", null: false
    t.datetime "created_at", null: false
    t.jsonb "metadata", default: {}, null: false
    t.index ["action", "created_at"], name: "index_admin_audit_events_on_action_and_created_at"
    t.index ["actor_id", "created_at"], name: "index_admin_audit_events_on_actor_id_and_created_at"
    t.index ["actor_id"], name: "index_admin_audit_events_on_actor_id"
    t.index ["created_at"], name: "index_admin_audit_events_on_created_at"
    t.index ["subject_type", "subject_id"], name: "index_admin_audit_events_on_subject_type_and_subject_id"
    t.check_constraint "jsonb_typeof(metadata) = 'object'::text", name: "admin_audit_events_metadata_object_check"
  end

  create_table "admin_tokens", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", limit: 60, null: false
    t.string "token_digest", limit: 64, null: false
    t.datetime "last_used_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["token_digest"], name: "index_admin_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_admin_tokens_on_user_id"
  end

  create_table "analytics_daily_snapshots", force: :cascade do |t|
    t.date "day", null: false
    t.string "key", limit: 60, null: false
    t.bigint "value", default: 0, null: false
    t.index ["day", "key"], name: "index_analytics_daily_snapshots_on_day_and_key", unique: true
  end

  create_table "analytics_events", force: :cascade do |t|
    t.string "name", limit: 40, null: false
    t.jsonb "props", default: {}, null: false
    t.datetime "occurred_at", null: false
    t.bigint "visit_id"
    t.bigint "user_id"
    t.string "dedupe_key", limit: 60
    t.index ["name", "occurred_at"], name: "index_analytics_events_on_name_and_occurred_at"
    t.index ["occurred_at"], name: "index_analytics_events_on_occurred_at", using: :brin
    t.index ["user_id", "dedupe_key"], name: "index_analytics_events_on_user_id_and_dedupe_key", unique: true, where: "(dedupe_key IS NOT NULL)"
    t.index ["user_id", "occurred_at"], name: "index_analytics_events_hackatime_linked", where: "((name)::text = 'hackatime_linked'::text)"
    t.index ["user_id", "occurred_at"], name: "index_analytics_events_on_user_id_and_occurred_at"
    t.index ["visit_id"], name: "index_analytics_events_on_visit_id"
    t.check_constraint "jsonb_typeof(props) = 'object'::text", name: "analytics_events_props_object_check"
    t.check_constraint "name::text ~ '^[a-z][a-z0-9_]*$'::text", name: "analytics_events_name_check"
    t.check_constraint "octet_length(props::text) <= 400", name: "analytics_events_props_size_check"
  end

  create_table "analytics_site_days", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.date "day", null: false
    t.index ["day"], name: "index_analytics_site_days_on_day"
    t.index ["user_id", "day"], name: "index_analytics_site_days_on_user_id_and_day", unique: true
  end

  create_table "analytics_visits", force: :cascade do |t|
    t.string "visit_key", limit: 32, null: false
    t.bigint "user_id"
    t.datetime "started_at", null: false
    t.string "referral_slug", limit: 32
    t.string "utm_source", limit: 32
    t.string "utm_medium", limit: 32
    t.string "utm_campaign", limit: 40
    t.string "referrer_kind", limit: 12, default: "direct", null: false
    t.string "device_class", limit: 10, default: "unknown", null: false
    t.string "entry_route", limit: 80
    t.string "browser_family", limit: 8
    t.string "in_app", limit: 12
    t.index ["started_at"], name: "index_analytics_visits_on_started_at"
    t.index ["user_id"], name: "index_analytics_visits_on_user_id"
    t.index ["visit_key"], name: "index_analytics_visits_on_visit_key", unique: true
    t.check_constraint "browser_family::text = ANY (ARRAY['chrome'::character varying::text, 'safari'::character varying::text, 'firefox'::character varying::text, 'edge'::character varying::text, 'other'::character varying::text])", name: "analytics_visits_browser_family_check"
    t.check_constraint "device_class::text = ANY (ARRAY['desktop'::character varying::text, 'mobile'::character varying::text, 'tablet'::character varying::text, 'unknown'::character varying::text])", name: "analytics_visits_device_class_check"
    t.check_constraint "in_app::text = ANY (ARRAY['slack'::character varying::text, 'discord'::character varying::text, 'instagram'::character varying::text, 'other_inapp'::character varying::text, 'none'::character varying::text])", name: "analytics_visits_in_app_check"
    t.check_constraint "referrer_kind::text = ANY (ARRAY['direct'::character varying::text, 'search'::character varying::text, 'social'::character varying::text, 'hack_club'::character varying::text, 'other'::character varying::text])", name: "analytics_visits_referrer_kind_check"
  end

  create_table "boss_images", force: :cascade do |t|
    t.binary "content"
    t.integer "width", null: false
    t.integer "height", null: false
    t.integer "byte_size", null: false
    t.string "sha256", limit: 64, null: false
    t.string "alt", limit: 200
    t.boolean "enabled", default: true, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "storage_key", limit: 120
    t.string "storage_content_type", limit: 40
    t.index ["sha256"], name: "index_boss_images_on_sha256", unique: true
    t.index ["storage_key"], name: "index_boss_images_on_storage_key", unique: true, where: "(storage_key IS NOT NULL)"
    t.check_constraint "(storage_key IS NULL) = (storage_content_type IS NULL) AND (storage_key IS NULL OR storage_key::text ~ '^images/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.webp$'::text AND storage_content_type::text = 'image/webp'::text)", name: "boss_images_storage_key_check"
    t.check_constraint "NOT enabled OR COALESCE(char_length(btrim(alt::text)), 0) >= 1", name: "boss_images_enabled_alt_check"
    t.check_constraint "alt IS NULL OR char_length(alt::text) <= 200", name: "boss_images_alt_check"
    t.check_constraint "content IS NOT NULL OR storage_key IS NOT NULL", name: "boss_images_stored_somewhere_check"
    t.check_constraint "width > 0 AND height > 0 AND byte_size >= 1 AND byte_size <= 5000000 AND octet_length(content) = byte_size AND sha256::text ~ '^[0-9a-f]{64}$'::text AND SUBSTRING(content FROM 1 FOR 4) = '\\x52494646'::bytea AND SUBSTRING(content FROM 9 FOR 4) = '\\x57454250'::bytea", name: "boss_images_content_check"
  end

  create_table "boss_names", force: :cascade do |t|
    t.string "name", limit: 60, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((name)::text)", name: "index_boss_names_on_lower_name", unique: true
    t.check_constraint "char_length(btrim(name::text)) >= 1 AND char_length(btrim(name::text)) <= 60", name: "boss_names_name_check"
  end

  create_table "boss_settings", force: :cascade do |t|
    t.integer "next_hp", null: false
    t.integer "next_hp_per_hour_milli", null: false
    t.datetime "names_seeded_at"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.check_constraint "id = 1", name: "boss_settings_singleton_check"
    t.check_constraint "next_hp >= 1 AND next_hp <= 100000", name: "boss_settings_next_hp_check"
    t.check_constraint "next_hp_per_hour_milli >= 100 AND next_hp_per_hour_milli <= 1000000", name: "boss_settings_next_rate_check"
  end

  create_table "bosses", force: :cascade do |t|
    t.string "name", limit: 60, null: false
    t.string "art_key", limit: 40
    t.date "starts_on"
    t.date "ends_on"
    t.integer "hp_seconds"
    t.datetime "defeated_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.binary "art_content"
    t.integer "art_width"
    t.integer "art_height"
    t.integer "art_byte_size"
    t.string "art_sha256", limit: 64
    t.string "art_alt", limit: 200
    t.integer "lock_version", default: 0, null: false
    t.datetime "spawned_at"
    t.datetime "closed_at"
    t.integer "hp", null: false
    t.integer "hp_per_hour_milli", null: false
    t.integer "number", null: false
    t.datetime "ended_at"
    t.bigint "boss_image_id"
    t.string "art_storage_key", limit: 120
    t.index "(true)", name: "bosses_one_live", unique: true, where: "(ended_at IS NULL)"
    t.index ["art_storage_key"], name: "index_bosses_on_art_storage_key", unique: true, where: "(art_storage_key IS NOT NULL)"
    t.index ["boss_image_id"], name: "index_bosses_on_boss_image_id"
    t.index ["number"], name: "index_bosses_on_number", unique: true
    t.index ["starts_on"], name: "index_bosses_on_starts_on", unique: true
    t.check_constraint "art_alt IS NULL OR char_length(art_alt::text) <= 200", name: "bosses_art_alt_check"
    t.check_constraint "art_content IS NULL AND art_width IS NULL AND art_height IS NULL AND art_byte_size IS NULL AND art_sha256 IS NULL OR art_content IS NOT NULL AND art_width > 0 AND art_height > 0 AND art_byte_size >= 1 AND art_byte_size <= 5000000 AND octet_length(art_content) = art_byte_size AND art_sha256::text ~ '^[0-9a-f]{64}$'::text AND SUBSTRING(art_content FROM 1 FOR 4) = '\\x52494646'::bytea AND SUBSTRING(art_content FROM 9 FOR 4) = '\\x57454250'::bytea", name: "bosses_art_check"
    t.check_constraint "art_storage_key IS NULL OR art_storage_key::text ~ '^images/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.webp$'::text", name: "bosses_art_storage_key_check"
    t.check_constraint "char_length(btrim(name::text)) >= 1 AND char_length(btrim(name::text)) <= 60", name: "bosses_name_check"
    t.check_constraint "defeated_at IS NULL OR ended_at IS NOT NULL", name: "bosses_defeat_ends_check"
    t.check_constraint "ended_at IS NULL OR spawned_at IS NULL OR ended_at >= spawned_at", name: "bosses_ended_after_spawned_check"
    t.check_constraint "hp >= 1 AND hp <= 100000", name: "bosses_hp_range_check"
    t.check_constraint "hp_per_hour_milli >= 100 AND hp_per_hour_milli <= 1000000", name: "bosses_hp_per_hour_range_check"
  end

  create_table "coin_transactions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "amount", null: false
    t.string "kind", null: false
    t.string "reference_type", limit: 60
    t.bigint "reference_id"
    t.string "idempotency_key", limit: 120, null: false
    t.string "note", limit: 200
    t.string "created_by", limit: 40
    t.datetime "created_at", null: false
    t.index ["reference_type", "reference_id"], name: "index_coin_transactions_on_reference_type_and_reference_id"
    t.index ["user_id", "created_at"], name: "index_coin_transactions_on_user_id_and_created_at"
    t.index ["user_id", "idempotency_key"], name: "index_coin_transactions_on_user_id_and_idempotency_key", unique: true
    t.check_constraint "(kind::text = ANY (ARRAY['ship_approval'::character varying::text, 'streak_bonus'::character varying::text, 'refund'::character varying::text, 'quest_reward'::character varying::text, 'team_bonus'::character varying::text, 'ysws_import'::character varying::text, 'ysws_milestone'::character varying::text])) AND amount > 0 OR kind::text = 'purchase'::text AND amount < 0 OR kind::text = 'adjustment'::text", name: "coin_transactions_sign_v3_check"
    t.check_constraint "(reference_type IS NULL) = (reference_id IS NULL)", name: "coin_transactions_reference_check"
    t.check_constraint "amount <> 0", name: "coin_transactions_amount_check"
    t.check_constraint "char_length(idempotency_key::text) >= 1 AND char_length(idempotency_key::text) <= 120", name: "coin_transactions_idempotency_key_check"
    t.check_constraint "created_by IS NULL OR created_by::text ~ '^[a-z0-9_:.-]{1,40}$'::text", name: "coin_transactions_created_by_check"
    t.check_constraint "kind::text = ANY (ARRAY['ship_approval'::character varying::text, 'streak_bonus'::character varying::text, 'purchase'::character varying::text, 'refund'::character varying::text, 'adjustment'::character varying::text, 'quest_reward'::character varying::text, 'team_bonus'::character varying::text, 'ysws_import'::character varying::text, 'ysws_milestone'::character varying::text])", name: "coin_transactions_kind_v3_check"
    t.check_constraint "note IS NULL OR char_length(note::text) <= 200", name: "coin_transactions_note_check"
  end

  create_table "commit_skips", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "project_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "kind", default: "skip", null: false
    t.index ["user_id", "project_id", "created_at"], name: "index_commit_skips_on_user_id_and_project_id_and_created_at"
    t.check_constraint "kind::text = ANY (ARRAY['skip'::character varying::text, 'committed'::character varying::text])", name: "commit_skips_kind_check"
  end

  create_table "daily_results", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.date "local_date", null: false
    t.integer "raw_seconds", null: false
    t.boolean "quick_met", null: false
    t.boolean "goal_met", null: false
    t.boolean "freeze_used", default: false, null: false
    t.integer "streak_15", null: false
    t.integer "goal_streak", null: false
    t.boolean "freeze_available", null: false
    t.integer "days_since_freeze", default: 0, null: false
    t.integer "bonus_bps", default: 0, null: false
    t.datetime "created_at", null: false
    t.integer "personal_goal_minutes"
    t.integer "personal_goal_streak"
    t.datetime "last_mark_at"
    t.index ["user_id", "local_date"], name: "index_daily_results_on_user_id_and_local_date", unique: true
    t.check_constraint "NOT (bonus_bps > 0 AND NOT quick_met)", name: "daily_results_bonus_needs_quick_check"
    t.check_constraint "NOT (bonus_bps > 0 AND streak_15 = 0)", name: "daily_results_bonus_needs_streak_check"
    t.check_constraint "NOT (freeze_used AND bonus_bps > 0)", name: "daily_results_freeze_no_bonus_check"
    t.check_constraint "NOT (freeze_used AND freeze_available)", name: "daily_results_freeze_spent_check"
    t.check_constraint "NOT (freeze_used AND quick_met)", name: "daily_results_freeze_not_on_met_day_check"
    t.check_constraint "NOT (freeze_used AND streak_15 = 0)", name: "daily_results_freeze_needs_streak_check"
    t.check_constraint "bonus_bps >= 0 AND bonus_bps <= 10000", name: "daily_results_bonus_bps_check"
    t.check_constraint "personal_goal_minutes IS NULL OR personal_goal_minutes >= 1 AND personal_goal_minutes <= 1440", name: "daily_results_personal_goal_minutes_check"
    t.check_constraint "personal_goal_streak IS NULL OR personal_goal_streak >= 0", name: "daily_results_personal_goal_streak_check"
    t.check_constraint "raw_seconds >= 0 AND raw_seconds <= 86400", name: "daily_results_raw_seconds_check"
    t.check_constraint "streak_15 >= 0 AND goal_streak >= 0 AND days_since_freeze >= 0", name: "daily_results_counters_check"
  end

  create_table "day_marks", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.date "local_date", null: false
    t.datetime "reached_at"
    t.string "source", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "local_date"], name: "index_day_marks_on_user_id_and_local_date", unique: true
    t.index ["user_id"], name: "index_day_marks_on_user_id"
    t.check_constraint "source::text = ANY (ARRAY['heartbeats'::character varying::text, 'sync'::character varying::text])", name: "day_marks_source_check"
  end

  create_table "dm_decisions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.datetime "ran_at", null: false
    t.string "trigger", limit: 12, null: false
    t.string "level", limit: 16, default: "normal", null: false
    t.string "winner_key", limit: 60
    t.string "winner_lane", limit: 10
    t.bigint "send_id"
    t.jsonb "candidates", default: [], null: false
    t.jsonb "suppressed", default: [], null: false
    t.jsonb "state", default: {}, null: false
    t.boolean "swallowed_critical", default: false, null: false
    t.datetime "created_at", null: false
    t.index ["ran_at"], name: "index_dm_decisions_on_ran_at"
    t.index ["ran_at"], name: "index_dm_decisions_swallowed", where: "swallowed_critical"
    t.index ["user_id", "ran_at"], name: "index_dm_decisions_on_user_id_and_ran_at"
  end

  create_table "dm_messages", force: :cascade do |t|
    t.string "key", limit: 60, null: false
    t.string "name", limit: 120, null: false
    t.text "description"
    t.string "trigger", limit: 60, null: false
    t.string "audience", limit: 60, default: "everyone", null: false
    t.string "preference_kind", limit: 40
    t.boolean "enabled", default: false, null: false
    t.integer "cooldown_hours", default: 0, null: false
    t.integer "max_sends_per_user"
    t.boolean "counts_toward_caps", default: true, null: false
    t.integer "holdout_percent", default: 0, null: false
    t.datetime "test_started_at"
    t.bigint "winner_variant_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "lane", limit: 10, default: "comfort", null: false
    t.index ["key"], name: "index_dm_messages_on_key", unique: true
    t.check_constraint "holdout_percent >= 0 AND holdout_percent <= 100", name: "dm_messages_holdout_percent_check"
    t.check_constraint "lane::text = ANY (ARRAY['critical'::character varying, 'comfort'::character varying, 'delight'::character varying]::text[])", name: "dm_messages_lane_check"
  end

  create_table "dm_sends", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "dm_message_id", null: false
    t.bigint "dm_variant_id"
    t.string "subject_key", limit: 100, null: false
    t.boolean "holdout", default: false, null: false
    t.string "status", limit: 20, default: "queued", null: false
    t.string "skip_reason", limit: 40
    t.string "token", limit: 64, null: false
    t.jsonb "vars", default: {}, null: false
    t.bigint "notification_id"
    t.string "slack_channel", limit: 40
    t.string "slack_ts", limit: 40
    t.string "gif_url", limit: 500
    t.datetime "sent_at"
    t.integer "clicks", default: 0, null: false
    t.datetime "clicked_at"
    t.datetime "acted_at"
    t.string "action", limit: 60
    t.datetime "opted_out_at"
    t.datetime "converted_at"
    t.boolean "test", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "retired_at"
    t.datetime "last_edited_at"
    t.bigint "host_send_id"
    t.index ["dm_message_id", "created_at"], name: "index_dm_sends_on_dm_message_id_and_created_at"
    t.index ["dm_variant_id"], name: "index_dm_sends_on_dm_variant_id"
    t.index ["host_send_id"], name: "index_dm_sends_on_host_send_id", where: "(host_send_id IS NOT NULL)"
    t.index ["notification_id"], name: "index_dm_sends_on_notification_id"
    t.index ["token"], name: "index_dm_sends_on_token", unique: true
    t.index ["user_id", "dm_message_id", "subject_key"], name: "index_dm_sends_one_offer_per_subject", unique: true
    t.index ["user_id", "sent_at"], name: "index_dm_sends_on_user_id_and_sent_at"
    t.index ["user_id", "slack_ts"], name: "index_dm_sends_live_cards", where: "((slack_ts IS NOT NULL) AND (retired_at IS NULL))"
    t.check_constraint "status::text = ANY (ARRAY['held_out'::character varying, 'queued'::character varying, 'sent'::character varying, 'skipped'::character varying, 'failed'::character varying]::text[])", name: "dm_sends_status_check"
  end

  create_table "dm_variants", force: :cascade do |t|
    t.bigint "dm_message_id", null: false
    t.string "label", limit: 60, null: false
    t.text "body", null: false
    t.jsonb "buttons", default: [], null: false
    t.jsonb "gifs", default: [], null: false
    t.integer "weight", default: 1, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "blocks"
    t.index ["dm_message_id", "label"], name: "index_dm_variants_on_dm_message_id_and_label", unique: true
    t.index ["dm_message_id"], name: "index_dm_variants_on_dm_message_id"
  end

  create_table "flipper_features", force: :cascade do |t|
    t.string "key", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_flipper_features_on_key", unique: true
  end

  create_table "flipper_gates", force: :cascade do |t|
    t.string "feature_key", null: false
    t.string "key", null: false
    t.text "value"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["feature_key", "key", "value"], name: "index_flipper_gates_on_feature_key_and_key_and_value", unique: true
  end

  create_table "github_connections", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "github_uid", null: false
    t.string "login", null: false
    t.text "access_token", null: false
    t.string "scopes", default: "", null: false
    t.datetime "connected_at", null: false
    t.boolean "needs_reconnect", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["github_uid"], name: "index_github_connections_on_github_uid", unique: true
    t.index ["user_id"], name: "index_github_connections_on_user_id", unique: true
    t.check_constraint "char_length(access_token) <= 4000", name: "github_connections_access_token_length_check"
    t.check_constraint "char_length(github_uid::text) >= 1 AND char_length(github_uid::text) <= 40", name: "github_connections_uid_length_check"
    t.check_constraint "char_length(login::text) >= 1 AND char_length(login::text) <= 39", name: "github_connections_login_length_check"
    t.check_constraint "char_length(scopes::text) <= 100", name: "github_connections_scopes_length_check"
  end

  create_table "hackatime_connections", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "hackatime_uid", null: false
    t.text "access_token", null: false
    t.text "refresh_token"
    t.string "scopes", default: "", null: false
    t.datetime "expires_at"
    t.datetime "connected_at", null: false
    t.datetime "last_synced_at"
    t.string "last_error_code", limit: 40
    t.boolean "needs_reconnect", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["hackatime_uid"], name: "index_hackatime_connections_on_hackatime_uid", unique: true
    t.index ["user_id"], name: "index_hackatime_connections_on_user_id", unique: true
    t.check_constraint "char_length(access_token) <= 4000", name: "hackatime_connections_access_token_length_check"
    t.check_constraint "char_length(hackatime_uid::text) >= 1 AND char_length(hackatime_uid::text) <= 40", name: "hackatime_connections_uid_length_check"
    t.check_constraint "char_length(scopes::text) <= 100", name: "hackatime_connections_scopes_length_check"
    t.check_constraint "last_error_code IS NULL OR last_error_code::text ~ '^[a-z0-9_]{1,40}$'::text", name: "hackatime_connections_last_error_code_check"
    t.check_constraint "refresh_token IS NULL OR char_length(refresh_token) <= 4000", name: "hackatime_connections_refresh_token_length_check"
  end

  create_table "hackatime_day_windows", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.date "local_date", null: false
    t.datetime "starts_at", null: false
    t.datetime "ends_at", null: false
    t.string "hackatime_uid", limit: 40, null: false
    t.datetime "created_at", null: false
    t.index ["hackatime_uid", "ends_at"], name: "index_hackatime_day_windows_on_hackatime_uid_and_ends_at"
    t.index ["user_id", "local_date"], name: "index_hackatime_day_windows_on_user_id_and_local_date", unique: true
    t.check_constraint "char_length(hackatime_uid::text) >= 1 AND char_length(hackatime_uid::text) <= 40", name: "hackatime_day_windows_uid_length_check"
    t.check_constraint "ends_at >= starts_at", name: "hackatime_day_windows_order_check"
  end

  create_table "hackatime_links", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "project_id", null: false
    t.string "hackatime_project", null: false
    t.string "link_method", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["project_id"], name: "index_hackatime_links_on_project_id"
    t.index ["user_id", "hackatime_project"], name: "index_hackatime_links_on_user_and_name", unique: true
    t.check_constraint "char_length(hackatime_project::text) >= 1 AND char_length(hackatime_project::text) <= 120 AND hackatime_project::text !~ '[[:cntrl:]]'::text AND hackatime_project::text = btrim(hackatime_project::text)", name: "hackatime_links_name_check"
    t.check_constraint "link_method::text = ANY (ARRAY['manual'::character varying::text, 'auto_repo'::character varying::text, 'confirmed'::character varying::text])", name: "hackatime_links_method_check"
  end

  create_table "hackatime_name_floors", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "hackatime_project", limit: 120, null: false
    t.date "cutoff_date", null: false
    t.string "cutoff_source", limit: 20, default: "approved_at", null: false
    t.string "source_record_id", limit: 40, null: false
    t.string "program", limit: 200
    t.decimal "other_hours", precision: 8, scale: 2
    t.datetime "lifted_at"
    t.bigint "lifted_by_id"
    t.string "lifted_reason", limit: 200
    t.jsonb "date_history", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "hackatime_project", "source_record_id"], name: "index_name_floors_on_person_name_record", unique: true
    t.index ["user_id"], name: "index_hackatime_name_floors_on_user_id"
    t.check_constraint "(lifted_at IS NULL) = (lifted_reason IS NULL)", name: "name_floors_lift_check"
    t.check_constraint "cutoff_source::text = ANY (ARRAY['approved_at'::character varying, 'cupid_reviewed'::character varying]::text[])", name: "name_floors_source_check"
  end

  create_table "hackatime_name_ranges", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "hackatime_project", limit: 120, null: false
    t.date "from_date", null: false
    t.date "to_date", null: false
    t.string "source_record_id", limit: 40, null: false
    t.string "program", limit: 200
    t.decimal "other_hours", precision: 8, scale: 2
    t.datetime "lifted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "hackatime_project", "source_record_id", "from_date"], name: "index_name_ranges_on_person_name_record_from", unique: true
    t.index ["user_id"], name: "index_hackatime_name_ranges_on_user_id"
    t.check_constraint "from_date <= to_date", name: "name_ranges_order_check"
  end

  create_table "hca_credentials", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "access_token", null: false
    t.string "scopes", default: "", null: false
    t.datetime "expires_at", null: false
    t.datetime "connected_at", null: false
    t.datetime "last_used_at"
    t.boolean "needs_reauth", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_hca_credentials_on_user_id", unique: true
    t.check_constraint "char_length(access_token) <= 4000", name: "hca_credentials_access_token_length_check"
    t.check_constraint "char_length(scopes::text) <= 300", name: "hca_credentials_scopes_length_check"
  end

  create_table "hour_entries", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.date "local_date", null: false
    t.integer "seconds", null: false
    t.string "hackatime_project", limit: 120
    t.string "source", null: false
    t.string "idempotency_key", limit: 120, null: false
    t.string "note", limit: 200
    t.string "created_by", limit: 40
    t.datetime "recorded_at", default: -> { "CURRENT_TIMESTAMP" }, null: false
    t.index ["local_date"], name: "index_hour_entries_on_local_date"
    t.index ["user_id", "idempotency_key"], name: "index_hour_entries_on_user_id_and_idempotency_key", unique: true
    t.index ["user_id", "local_date"], name: "index_hour_entries_on_user_id_and_local_date"
    t.check_constraint "char_length(idempotency_key::text) >= 1 AND char_length(idempotency_key::text) <= 120", name: "hour_entries_idempotency_key_check"
    t.check_constraint "created_by IS NULL OR created_by::text ~ '^[a-z0-9_:.-]{1,40}$'::text", name: "hour_entries_created_by_check"
    t.check_constraint "hackatime_project IS NULL OR char_length(hackatime_project::text) >= 1 AND char_length(hackatime_project::text) <= 120", name: "hour_entries_hackatime_project_check"
    t.check_constraint "note IS NULL OR char_length(note::text) >= 1 AND char_length(note::text) <= 200", name: "hour_entries_note_length_check"
    t.check_constraint "seconds <> 0 AND seconds >= '-86400'::integer AND seconds <= 86400", name: "hour_entries_seconds_check"
    t.check_constraint "source::text = 'adjustment'::text OR seconds > 0", name: "hour_entries_positive_unless_adjustment_check"
    t.check_constraint "source::text = 'hackatime'::text OR note IS NOT NULL", name: "hour_entries_note_required_check"
    t.check_constraint "source::text = ANY (ARRAY['hackatime'::character varying::text, 'manual'::character varying::text, 'adjustment'::character varying::text])", name: "hour_entries_source_check"
  end

  create_table "imported_ships", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "ysws", limit: 40, null: false
    t.string "record_id", limit: 40, null: false
    t.string "title", limit: 100, null: false
    t.text "description"
    t.string "code_url", limit: 300
    t.string "playable_url", limit: 300
    t.binary "screenshot"
    t.date "approved_on"
    t.decimal "hours", precision: 7, scale: 2
    t.bigint "project_id"
    t.datetime "picked_at"
    t.datetime "declined_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["project_id"], name: "index_imported_ships_on_project_id"
    t.index ["user_id", "ysws"], name: "index_imported_ships_on_user_id_and_ysws"
    t.index ["user_id"], name: "index_imported_ships_on_user_id"
    t.index ["ysws", "record_id"], name: "index_imported_ships_on_ysws_and_record_id", unique: true
    t.check_constraint "screenshot IS NULL OR octet_length(screenshot) <= 5000000", name: "imported_ships_screenshot_size_check"
  end

  create_table "job_runs", force: :cascade do |t|
    t.string "name", limit: 60, null: false
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.string "status", limit: 10, default: "running", null: false
    t.string "error_class", limit: 80
    t.string "error_reason", limit: 80
    t.jsonb "counts", default: {}, null: false
    t.string "revision", limit: 40
    t.index ["name", "started_at"], name: "index_job_runs_on_name_and_started_at", order: { started_at: :desc }
    t.check_constraint "jsonb_typeof(counts) = 'object'::text", name: "job_runs_counts_check"
    t.check_constraint "status::text = ANY (ARRAY['running'::character varying::text, 'ok'::character varying::text, 'failed'::character varying::text])", name: "job_runs_status_check"
  end

  create_table "link_suggestions", force: :cascade do |t|
    t.bigint "project_id", null: false
    t.string "hackatime_project", null: false
    t.string "state", default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["project_id", "hackatime_project"], name: "index_link_suggestions_on_project_and_name", unique: true
    t.check_constraint "char_length(hackatime_project::text) >= 1 AND char_length(hackatime_project::text) <= 120 AND hackatime_project::text !~ '[[:cntrl:]]'::text AND hackatime_project::text = btrim(hackatime_project::text)", name: "link_suggestions_name_check"
    t.check_constraint "state::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'declined'::character varying::text])", name: "link_suggestions_state_check"
  end

  create_table "merch_claims", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "boss_id"
    t.string "item_key", limit: 60, null: false
    t.string "item_name", limit: 100, null: false
    t.string "status", default: "requested", null: false
    t.datetime "claimed_at", null: false
    t.datetime "fulfilled_at"
    t.datetime "cancelled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.date "week_starts_on"
    t.index ["boss_id"], name: "index_merch_claims_on_boss_id"
    t.index ["status", "claimed_at"], name: "index_merch_claims_on_status_and_claimed_at"
    t.index ["user_id", "boss_id"], name: "index_merch_claims_on_user_id_and_boss_id", unique: true
    t.index ["user_id", "week_starts_on"], name: "index_merch_claims_on_user_id_and_week_starts_on", unique: true
    t.check_constraint "(status::text = 'cancelled'::text) = (cancelled_at IS NOT NULL)", name: "merch_claims_cancelled_at_check"
    t.check_constraint "(status::text = 'fulfilled'::text) = (fulfilled_at IS NOT NULL)", name: "merch_claims_fulfilled_at_check"
    t.check_constraint "char_length(item_key::text) >= 1 AND char_length(item_name::text) >= 1", name: "merch_claims_item_check"
    t.check_constraint "status::text = ANY (ARRAY['requested'::character varying::text, 'fulfilled'::character varying::text, 'cancelled'::character varying::text])", name: "merch_claims_status_check"
    t.check_constraint "week_starts_on IS NULL OR EXTRACT(dow FROM week_starts_on) = 5::numeric", name: "merch_claims_week_friday_check"
  end

  create_table "notification_preferences", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "kind", null: false
    t.boolean "enabled", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "channel", default: "slack_dm", null: false
    t.index ["user_id", "kind", "channel"], name: "index_notification_preferences_on_user_kind_channel", unique: true
    t.check_constraint "channel::text = ANY (ARRAY['slack_dm'::character varying::text, 'email'::character varying::text])", name: "notification_preferences_channel_check"
    t.check_constraint "kind::text = ANY (ARRAY['daily_reminder'::character varying, 'link_question'::character varying, 'ship_reminder'::character varying, 'ship_mvp'::character varying, 'ship_approved'::character varying, 'ship_rejected'::character varying, 'returning_nudge'::character varying, 'nps_prompt'::character varying, 'order_shipped'::character varying, 'order_fulfilled'::character varying, 'order_cancelled'::character varying, 'order_refunded'::character varying, 'crew_join_request'::character varying, 'ship_changes_needed'::character varying, 'dm'::character varying]::text[])", name: "notification_preferences_kind_check"
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "kind", null: false
    t.string "channel", default: "slack_dm", null: false
    t.string "status", default: "pending", null: false
    t.datetime "scheduled_for", null: false
    t.datetime "due_at", null: false
    t.integer "attempts", default: 0, null: false
    t.string "last_error_code", limit: 40
    t.datetime "sent_at"
    t.string "idempotency_key", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "subject_id"
    t.index ["idempotency_key"], name: "index_notifications_on_idempotency_key", unique: true
    t.index ["status", "due_at"], name: "index_notifications_on_status_and_due_at"
    t.index ["subject_id"], name: "index_notifications_on_pending_subject_id", where: "(((status)::text = 'pending'::text) AND (subject_id IS NOT NULL))"
    t.index ["user_id", "kind"], name: "index_notifications_one_pending_per_user_kind", unique: true, where: "(((status)::text = 'pending'::text) AND ((kind)::text = 'daily_reminder'::text))"
    t.index ["user_id"], name: "index_notifications_on_user_id"
    t.check_constraint "attempts >= 0 AND attempts <= 10", name: "notifications_attempts_check"
    t.check_constraint "channel::text = ANY (ARRAY['slack_dm'::character varying::text, 'email'::character varying::text])", name: "notifications_channel_check"
    t.check_constraint "kind::text = ANY (ARRAY['daily_reminder'::character varying, 'link_question'::character varying, 'ship_reminder'::character varying, 'ship_mvp'::character varying, 'ship_approved'::character varying, 'ship_rejected'::character varying, 'returning_nudge'::character varying, 'nps_prompt'::character varying, 'order_shipped'::character varying, 'order_fulfilled'::character varying, 'order_cancelled'::character varying, 'order_refunded'::character varying, 'crew_join_request'::character varying, 'ship_changes_needed'::character varying, 'dm'::character varying]::text[])", name: "notifications_kind_check"
    t.check_constraint "last_error_code IS NULL OR last_error_code::text ~ '^[a-z0-9_]{1,40}$'::text", name: "notifications_last_error_code_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text, 'cancelled'::character varying::text, 'skipped'::character varying::text])", name: "notifications_status_check"
  end

  create_table "nps_airtable_pushes", force: :cascade do |t|
    t.bigint "nps_response_id", null: false
    t.string "push_key", limit: 16, null: false
    t.string "status", default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "next_attempt_at", null: false
    t.datetime "in_flight_at"
    t.string "airtable_record_id", limit: 20
    t.string "last_error_code", limit: 40
    t.datetime "sent_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "update_requested_at"
    t.datetime "synced_at"
    t.index ["nps_response_id"], name: "index_nps_airtable_pushes_on_nps_response_id", unique: true
    t.index ["push_key"], name: "index_nps_airtable_pushes_on_push_key", unique: true
    t.index ["status", "next_attempt_at"], name: "index_nps_airtable_pushes_on_status_and_next_attempt_at"
    t.index ["update_requested_at"], name: "index_nps_airtable_pushes_on_update_requested_at", where: "(update_requested_at IS NOT NULL)"
    t.check_constraint "attempts >= 0 AND attempts <= 10", name: "nps_airtable_pushes_attempts_check"
    t.check_constraint "last_error_code IS NULL OR last_error_code::text ~ '^[a-z0-9_]{1,40}$'::text", name: "nps_airtable_pushes_error_code_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text, 'needs_review'::character varying::text])", name: "nps_airtable_pushes_status_check"
  end

  create_table "nps_asks", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "stage", null: false
    t.datetime "opened_at", null: false
    t.datetime "closed_at"
    t.string "outcome"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "stage"], name: "index_nps_asks_on_user_id_and_stage", unique: true
    t.index ["user_id"], name: "index_nps_asks_open_on_user_id", where: "(closed_at IS NULL)"
    t.check_constraint "(closed_at IS NULL) = (outcome IS NULL)", name: "nps_asks_closed_with_outcome_check"
    t.check_constraint "outcome IS NULL OR (outcome::text = ANY (ARRAY['answered'::character varying, 'dismissed'::character varying, 'moot'::character varying, 'expired'::character varying]::text[]))", name: "nps_asks_outcome_check"
    t.check_constraint "stage::text = ANY (ARRAY['played'::character varying, 'stuck'::character varying, 'closing'::character varying]::text[])", name: "nps_asks_stage_check"
  end

  create_table "nps_responses", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "score"
    t.string "comment", limit: 300
    t.datetime "answered_at", null: false
    t.date "prompt_window_date", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source", default: "slack_dm", null: false
    t.string "doing_well", limit: 2000
    t.string "improve", limit: 2000
    t.date "answered_on", null: false
    t.datetime "text_added_at"
    t.datetime "text_written_at"
    t.bigint "analytics_visit_id"
    t.string "stage"
    t.integer "counted_seconds"
    t.integer "ships_submitted"
    t.integer "days_since_onboarding"
    t.index ["analytics_visit_id"], name: "index_nps_responses_on_analytics_visit_id"
    t.index ["answered_at"], name: "index_nps_responses_on_answered_at"
    t.index ["user_id", "answered_at"], name: "index_nps_responses_on_user_id_and_answered_at"
    t.index ["user_id", "answered_on"], name: "index_nps_responses_on_user_id_and_answered_on", unique: true
    t.index ["user_id", "prompt_window_date"], name: "index_nps_responses_on_user_id_and_prompt_window_date"
    t.check_constraint "comment IS NULL OR char_length(comment::text) <= 300", name: "nps_responses_comment_length_check"
    t.check_constraint "doing_well IS NULL OR char_length(doing_well::text) <= 2000", name: "nps_responses_doing_well_length_check"
    t.check_constraint "improve IS NULL OR char_length(improve::text) <= 2000", name: "nps_responses_improve_length_check"
    t.check_constraint "score IS NULL OR score >= 0 AND score <= 10", name: "nps_responses_score_check"
    t.check_constraint "source::text = ANY (ARRAY['slack_dm'::character varying::text, 'orpheus'::character varying::text, 'strip'::character varying::text, 'link'::character varying::text])", name: "nps_responses_source_check"
  end

  create_table "nps_states", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.datetime "last_answered_at"
    t.datetime "last_dismissed_at"
    t.integer "dismissals_in_a_row", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_nps_states_on_user_id", unique: true
    t.check_constraint "dismissals_in_a_row >= 0", name: "nps_states_dismissals_check"
  end

  create_table "ops_states", force: :cascade do |t|
    t.string "key", limit: 120, null: false
    t.string "value", limit: 500
    t.datetime "changed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_ops_states_on_key", unique: true
  end

  create_table "order_addresses", force: :cascade do |t|
    t.bigint "order_id", null: false
    t.bigint "user_id", null: false
    t.text "recipient_name", null: false
    t.text "line_1", null: false
    t.text "line_2"
    t.text "city", null: false
    t.text "state"
    t.text "postal_code"
    t.text "phone_number"
    t.string "country", limit: 2, null: false
    t.string "hca_address_id", limit: 80
    t.datetime "purge_after"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["order_id"], name: "index_order_addresses_on_order_id", unique: true
    t.index ["purge_after"], name: "index_order_addresses_on_purge_after", where: "(purge_after IS NOT NULL)"
    t.index ["user_id"], name: "index_order_addresses_on_user_id"
    t.check_constraint "country::text ~ '^[A-Z]{2}$'::text", name: "order_addresses_country_check"
    t.check_constraint "hca_address_id IS NULL OR char_length(hca_address_id::text) >= 1 AND char_length(hca_address_id::text) <= 80", name: "order_addresses_hca_address_id_check"
  end

  create_table "order_events", force: :cascade do |t|
    t.bigint "order_id", null: false
    t.bigint "actor_id"
    t.string "actor_kind", limit: 10, null: false
    t.string "action", limit: 20, null: false
    t.string "from_status", limit: 20
    t.string "to_status", limit: 20
    t.string "reason_code", limit: 30
    t.string "note", limit: 300
    t.datetime "created_at", null: false
    t.integer "options_revision"
    t.integer "coins_change"
    t.index ["actor_id"], name: "index_order_events_on_actor_id", where: "(actor_id IS NOT NULL)"
    t.index ["order_id", "created_at"], name: "index_order_events_on_order_id_and_created_at"
    t.check_constraint "(action::text = 'options_changed'::text) = (options_revision IS NOT NULL)", name: "order_events_options_revision_check"
    t.check_constraint "action::text = ANY (ARRAY['held'::character varying::text, 'released'::character varying::text, 'shipped'::character varying::text, 'fulfilled'::character varying::text, 'cancelled'::character varying::text, 'refunded'::character varying::text, 'tracking_updated'::character varying::text, 'note_added'::character varying::text, 'address_changed'::character varying::text, 'address_revealed'::character varying::text, 'address_purged'::character varying::text, 'options_changed'::character varying::text])", name: "order_events_action_check"
    t.check_constraint "actor_kind::text = 'staff'::text OR actor_id IS NULL", name: "order_events_actor_check"
    t.check_constraint "actor_kind::text = ANY (ARRAY['buyer'::character varying::text, 'staff'::character varying::text, 'system'::character varying::text])", name: "order_events_actor_kind_check"
    t.check_constraint "coins_change IS NULL OR action::text = 'options_changed'::text", name: "order_events_coins_change_check"
    t.check_constraint "from_status IS NULL OR (from_status::text = ANY (ARRAY['requested'::character varying::text, 'on_hold'::character varying::text, 'shipped'::character varying::text, 'fulfilled'::character varying::text, 'cancelled'::character varying::text, 'refunded'::character varying::text]))", name: "order_events_from_status_check"
    t.check_constraint "note IS NULL OR char_length(note::text) >= 1 AND char_length(note::text) <= 300 AND note::text !~ '[[:cntrl:]]'::text", name: "order_events_note_check"
    t.check_constraint "options_revision IS NULL OR options_revision >= 1", name: "order_events_options_revision_positive_check"
    t.check_constraint "reason_code IS NULL OR reason_code::text ~ '^[a-z_]{2,30}$'::text", name: "order_events_reason_code_check"
    t.check_constraint "to_status IS NULL OR (to_status::text = ANY (ARRAY['requested'::character varying::text, 'on_hold'::character varying::text, 'shipped'::character varying::text, 'fulfilled'::character varying::text, 'cancelled'::character varying::text, 'refunded'::character varying::text]))", name: "order_events_to_status_check"
  end

  create_table "order_option_selections", force: :cascade do |t|
    t.bigint "order_id", null: false
    t.bigint "shop_option_group_id", null: false
    t.bigint "shop_option_id", null: false
    t.string "group_key", limit: 40, null: false
    t.string "option_key", limit: 40, null: false
    t.string "group_label", limit: 40, null: false
    t.string "option_label", limit: 40, null: false
    t.integer "group_position", default: 0, null: false
    t.integer "coins_delta", null: false
    t.integer "revision", default: 0, null: false
    t.integer "superseded_at_revision"
    t.datetime "created_at", null: false
    t.index ["order_id", "shop_option_group_id", "revision"], name: "index_order_option_selections_on_order_group_revision", unique: true
    t.index ["order_id", "shop_option_group_id"], name: "index_order_option_selections_one_current_per_group", unique: true, where: "(superseded_at_revision IS NULL)"
    t.index ["shop_option_group_id"], name: "index_order_option_selections_on_shop_option_group_id"
    t.index ["shop_option_id"], name: "index_order_option_selections_current_option", where: "(superseded_at_revision IS NULL)"
    t.index ["shop_option_id"], name: "index_order_option_selections_on_shop_option_id"
    t.check_constraint "char_length(btrim(group_label::text)) >= 1 AND char_length(btrim(group_label::text)) <= 40 AND group_label::text !~ '[[:cntrl:]]'::text AND char_length(btrim(option_label::text)) >= 1 AND char_length(btrim(option_label::text)) <= 40 AND option_label::text !~ '[[:cntrl:]]'::text", name: "order_option_selections_label_check"
    t.check_constraint "coins_delta >= 0", name: "order_option_selections_coins_delta_check"
    t.check_constraint "group_key::text ~ '^[a-z0-9_]{1,40}$'::text AND option_key::text ~ '^[a-z0-9_]{1,40}$'::text", name: "order_option_selections_key_check"
    t.check_constraint "group_position >= 0 AND group_position <= 100000", name: "order_option_selections_group_position_check"
    t.check_constraint "revision >= 0", name: "order_option_selections_revision_check"
    t.check_constraint "superseded_at_revision IS NULL OR superseded_at_revision > revision", name: "order_option_selections_superseded_check"
  end

  create_table "orders", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "prize_key", limit: 60, null: false
    t.string "prize_name", limit: 100, null: false
    t.integer "coins", null: false
    t.string "kind", null: false
    t.string "status", default: "requested", null: false
    t.string "idempotency_key", limit: 100, null: false
    t.datetime "fulfilled_at"
    t.datetime "cancelled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "shipped_at"
    t.datetime "refunded_at"
    t.string "tracking_carrier", limit: 20
    t.string "tracking_number", limit: 60
    t.string "tracking_label", limit: 40
    t.integer "base_coins"
    t.integer "options_revision", default: 0, null: false
    t.integer "cost_cents"
    t.string "cost_region", limit: 3
    t.boolean "cost_estimated", default: false, null: false
    t.integer "paid_cents"
    t.index "(\nCASE status\n    WHEN 'requested'::text THEN 0\n    WHEN 'on_hold'::text THEN 1\n    WHEN 'shipped'::text THEN 2\n    ELSE 3\nEND), created_at DESC, id DESC", name: "index_orders_on_queue_order"
    t.index ["status", "created_at"], name: "index_orders_on_status_and_created_at"
    t.index ["user_id", "created_at"], name: "index_orders_on_user_id_and_created_at"
    t.index ["user_id", "idempotency_key"], name: "index_orders_on_user_id_and_idempotency_key", unique: true
    t.index ["user_id"], name: "index_orders_one_signup_sticker_per_user", unique: true, where: "((kind)::text = 'signup_sticker'::text)"
    t.check_constraint "(kind::text = ANY (ARRAY['signup_sticker'::character varying::text, 'event_sticker'::character varying::text])) AND coins = 0 OR kind::text = 'purchase'::text AND coins > 0", name: "orders_kind_coins_check"
    t.check_constraint "(status::text <> 'fulfilled'::text OR fulfilled_at IS NOT NULL) AND (fulfilled_at IS NULL OR (status::text = ANY (ARRAY['fulfilled'::character varying::text, 'refunded'::character varying::text])))", name: "orders_fulfilled_at_check"
    t.check_constraint "(status::text = 'cancelled'::text) = (cancelled_at IS NOT NULL)", name: "orders_cancelled_at_check"
    t.check_constraint "(status::text = 'refunded'::text) = (refunded_at IS NOT NULL)", name: "orders_refunded_at_check"
    t.check_constraint "(tracking_carrier IS NULL) = (tracking_number IS NULL)", name: "orders_tracking_pair_check"
    t.check_constraint "base_coins IS NULL OR base_coins > 0 AND base_coins <= coins", name: "orders_base_coins_check"
    t.check_constraint "char_length(idempotency_key::text) >= 1 AND char_length(idempotency_key::text) <= 100", name: "orders_idempotency_key_check"
    t.check_constraint "char_length(prize_key::text) >= 1 AND char_length(prize_name::text) >= 1", name: "orders_prize_check"
    t.check_constraint "coins >= 0", name: "orders_coins_check"
    t.check_constraint "cost_cents IS NOT NULL OR cost_region IS NULL AND NOT cost_estimated", name: "orders_cost_pair_check"
    t.check_constraint "cost_cents IS NULL OR cost_cents >= 1 AND cost_cents <= 1000000", name: "orders_cost_cents_check"
    t.check_constraint "cost_region IS NULL OR (cost_region::text = ANY (ARRAY['US'::character varying::text, 'CA'::character varying::text, 'UK'::character varying::text, 'EU'::character varying::text, 'AU'::character varying::text, 'IN'::character varying::text, 'ROW'::character varying::text]))", name: "orders_cost_region_check"
    t.check_constraint "kind::text = ANY (ARRAY['purchase'::character varying::text, 'signup_sticker'::character varying::text, 'event_sticker'::character varying::text])", name: "orders_kind_check"
    t.check_constraint "options_revision >= 0", name: "orders_options_revision_check"
    t.check_constraint "paid_cents IS NULL OR paid_cents >= 0 AND paid_cents <= 1000000", name: "orders_paid_cents_check"
    t.check_constraint "shipped_at IS NULL OR (status::text = ANY (ARRAY['shipped'::character varying::text, 'fulfilled'::character varying::text, 'refunded'::character varying::text]))", name: "orders_shipped_at_status_check"
    t.check_constraint "status::text <> 'shipped'::text OR shipped_at IS NOT NULL", name: "orders_shipped_at_check"
    t.check_constraint "status::text = ANY (ARRAY['requested'::character varying::text, 'on_hold'::character varying::text, 'shipped'::character varying::text, 'fulfilled'::character varying::text, 'cancelled'::character varying::text, 'refunded'::character varying::text])", name: "orders_status_check"
    t.check_constraint "tracking_carrier IS NULL OR tracking_carrier::text ~ '^[a-z_]{2,20}$'::text", name: "orders_tracking_carrier_check"
    t.check_constraint "tracking_label IS NULL OR tracking_carrier::text = 'other'::text AND char_length(tracking_label::text) >= 1 AND char_length(tracking_label::text) <= 40 AND tracking_label::text !~ '[[:cntrl:]]'::text", name: "orders_tracking_label_check"
    t.check_constraint "tracking_number IS NULL OR tracking_number::text ~ '^[A-Za-z0-9][A-Za-z0-9 -]{2,59}$'::text AND shipped_at IS NOT NULL", name: "orders_tracking_number_check"
  end

  create_table "plinko_drops", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.datetime "dropped_at", null: false
    t.date "local_date", null: false
    t.integer "slot", null: false
    t.integer "points", null: false
    t.bigint "seed", null: false
    t.string "idempotency_key", limit: 64, null: false
    t.index ["local_date"], name: "index_plinko_drops_on_local_date"
    t.index ["user_id", "dropped_at"], name: "index_plinko_drops_on_user_id_and_dropped_at"
    t.index ["user_id", "idempotency_key"], name: "index_plinko_drops_on_user_id_and_idempotency_key", unique: true
    t.check_constraint "char_length(idempotency_key::text) >= 8 AND char_length(idempotency_key::text) <= 64", name: "plinko_drops_key_length_check"
    t.check_constraint "points >= 0", name: "plinko_drops_points_check"
    t.check_constraint "slot >= 0", name: "plinko_drops_slot_check"
  end

  create_table "plinko_players", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "nickname", limit: 40, null: false
    t.boolean "leaderboard_opt_in", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((nickname)::text)", name: "index_plinko_players_on_lower_nickname", unique: true
    t.index ["leaderboard_opt_in"], name: "index_plinko_players_on_opt_in", where: "leaderboard_opt_in"
    t.index ["user_id"], name: "index_plinko_players_on_user_id", unique: true
  end

  create_table "privacy_request_tokens", force: :cascade do |t|
    t.string "jti", null: false
    t.string "request_id"
    t.string "action"
    t.boolean "dry_run"
    t.datetime "created_at", null: false
    t.index ["created_at"], name: "index_privacy_request_tokens_on_created_at"
    t.index ["jti"], name: "index_privacy_request_tokens_on_jti", unique: true
    t.check_constraint "action IS NULL OR (action::text = ANY (ARRAY['delete'::character varying::text, 'export'::character varying::text]))", name: "privacy_request_tokens_action_check"
    t.check_constraint "length(jti::text) >= 1 AND length(jti::text) <= 255", name: "privacy_request_tokens_jti_check"
    t.check_constraint "request_id IS NULL OR length(request_id::text) <= 255", name: "privacy_request_tokens_request_id_check"
  end

  create_table "project_reviews", force: :cascade do |t|
    t.bigint "project_id", null: false
    t.bigint "reviewer_id"
    t.string "status", null: false
    t.text "note"
    t.datetime "created_at", null: false
    t.index ["project_id", "created_at"], name: "index_project_reviews_on_project_id_and_created_at", order: { created_at: :desc }
    t.index ["reviewer_id"], name: "index_project_reviews_on_reviewer_id"
    t.check_constraint "note IS NULL OR char_length(note) <= 500", name: "project_reviews_note_length_check"
    t.check_constraint "status::text <> 'flagged'::text OR note IS NOT NULL AND note ~ '[^[:space:]]'::text", name: "project_reviews_flag_needs_note_check"
    t.check_constraint "status::text = ANY (ARRAY['ok'::character varying::text, 'flagged'::character varying::text])", name: "project_reviews_status_check"
  end

  create_table "projects", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", null: false
    t.string "kind", default: "undecided", null: false
    t.text "idea"
    t.string "repo_url"
    t.string "demo_url"
    t.string "status", default: "active", null: false
    t.string "guide_key"
    t.boolean "active", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "review_status", default: "unreviewed", null: false
    t.datetime "reviewed_at"
    t.jsonb "todos", default: [], null: false
    t.boolean "based_on_tutorial"
    t.string "tutorial_url"
    t.index ["id", "user_id"], name: "index_projects_on_id_and_user_id", unique: true
    t.index ["review_status", "created_at"], name: "index_projects_on_review_status_and_created_at"
    t.index ["user_id", "created_at"], name: "index_projects_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_projects_one_active_per_user", unique: true, where: "active"
    t.check_constraint "(review_status::text = 'unreviewed'::text) = (reviewed_at IS NULL)", name: "projects_reviewed_at_check"
    t.check_constraint "NOT active OR status::text = 'active'::text", name: "projects_active_not_archived_check"
    t.check_constraint "based_on_tutorial IS TRUE OR tutorial_url IS NULL", name: "projects_tutorial_url_needs_yes_check"
    t.check_constraint "char_length(idea) <= 500", name: "projects_idea_length_check"
    t.check_constraint "char_length(name::text) <= 60", name: "projects_name_check"
    t.check_constraint "demo_url IS NULL OR char_length(demo_url::text) <= 300 AND demo_url::text ~ '^https://[^[:space:]/?\#@]+([/?#][^[:space:]]*)?$'::text", name: "projects_demo_url_check"
    t.check_constraint "guide_key IS NULL OR (guide_key::text = ANY (ARRAY['sd'::character varying::text, 'playground'::character varying::text]))", name: "projects_guide_key_check"
    t.check_constraint "jsonb_typeof(todos) = 'array'::text AND jsonb_array_length(todos) <= 10", name: "projects_todos_check"
    t.check_constraint "kind::text = ANY (ARRAY['game'::character varying::text, 'website'::character varying::text, 'app'::character varying::text, 'tool'::character varying::text, 'hardware'::character varying::text, 'undecided'::character varying::text])", name: "projects_kind_check"
    t.check_constraint "repo_url IS NULL OR char_length(repo_url::text) <= 300 AND (repo_url::text ~ '^https://github\\.com/[a-z0-9-]{1,39}/(?!\\.+$)[a-z0-9._-]{1,100}$'::text OR repo_url::text !~ '^https://([a-z0-9-]+\\.)*github\\.com(/|$)'::text AND repo_url::text ~ '^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+(/[A-Za-z0-9._~-]+){2,6}$'::text)", name: "projects_repo_url_check"
    t.check_constraint "review_status::text = ANY (ARRAY['unreviewed'::character varying::text, 'ok'::character varying::text, 'flagged'::character varying::text])", name: "projects_review_status_check"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying::text, 'archived'::character varying::text])", name: "projects_status_check"
    t.check_constraint "tutorial_url IS NULL OR char_length(tutorial_url::text) <= 300 AND tutorial_url::text ~ '^https://[^[:space:]/?\#@]+([/?#][^[:space:]]*)?$'::text", name: "projects_tutorial_url_check"
  end

  create_table "quest_completions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "quest_id", null: false
    t.datetime "completed_at", null: false
    t.bigint "coin_transaction_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["coin_transaction_id"], name: "index_quest_completions_on_coin_transaction_id"
    t.index ["quest_id"], name: "index_quest_completions_on_quest_id"
    t.index ["user_id", "quest_id"], name: "index_quest_completions_on_user_id_and_quest_id", unique: true
    t.index ["user_id"], name: "index_quest_completions_pending_by_user", where: "(coin_transaction_id IS NULL)"
  end

  create_table "quests", force: :cascade do |t|
    t.date "starts_on", null: false
    t.date "ends_on", null: false
    t.string "goal_key", limit: 40
    t.jsonb "goal_params", default: {}, null: false
    t.integer "reward_coins"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "title", limit: 80
    t.text "description"
    t.boolean "legacy", default: false, null: false
    t.binary "image_content"
    t.integer "image_width"
    t.integer "image_height"
    t.string "image_sha256", limit: 64
    t.string "difficulty", default: "medium", null: false
    t.index ["starts_on"], name: "index_quests_on_starts_on"
    t.check_constraint "ends_on >= starts_on", name: "quests_dates_check"
    t.check_constraint "goal_key IS NULL OR (goal_key::text = ANY (ARRAY['code_days'::character varying::text, 'streak_days'::character varying::text, 'ship_project'::character varying::text, 'link_hackatime'::character varying::text, 'add_project'::character varying::text]))", name: "quests_goal_key_check"
    t.check_constraint "image_content IS NULL OR image_sha256 IS NOT NULL AND image_width > 0 AND image_height > 0", name: "quests_image_check"
    t.check_constraint "jsonb_typeof(goal_params) = 'object'::text", name: "quests_goal_params_check"
    t.check_constraint "legacy OR char_length(btrim(title::text)) >= 1 AND char_length(btrim(title::text)) <= 80 AND char_length(btrim(description)) >= 1", name: "quests_daily_text_check"
    t.check_constraint "reward_coins IS NULL OR reward_coins >= 1 AND reward_coins <= 1000", name: "quests_reward_coins_check"
  end

  create_table "r2_deletions", force: :cascade do |t|
    t.string "object_key", limit: 120, null: false
    t.datetime "enqueued_at", default: -> { "now()" }, null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "last_attempt_at"
    t.string "last_error_code", limit: 40
    t.datetime "deleted_at"
    t.index ["deleted_at"], name: "index_r2_deletions_finished_on_deleted_at", where: "(deleted_at IS NOT NULL)"
    t.index ["enqueued_at", "id"], name: "index_r2_deletions_pending_order", where: "(deleted_at IS NULL)"
    t.index ["object_key"], name: "index_r2_deletions_pending_on_object_key", unique: true, where: "(deleted_at IS NULL)"
    t.check_constraint "attempts >= 0", name: "r2_deletions_attempts_check"
    t.check_constraint "object_key::text ~ '^images/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.webp$'::text", name: "r2_deletions_object_key_check"
  end

  create_table "ship_cutoff_changes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "ship_id", null: false
    t.string "outcome", limit: 20, null: false
    t.integer "seconds_before", null: false
    t.integer "seconds_after", null: false
    t.jsonb "snapshot", default: {}, null: false
    t.datetime "restored_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ship_id"], name: "index_ship_cutoff_changes_on_ship_id", unique: true
    t.index ["user_id"], name: "index_ship_cutoff_changes_on_user_id"
    t.check_constraint "outcome::text = ANY (ARRAY['recomputed'::character varying, 'empty'::character varying, 'unreproducible'::character varying]::text[])", name: "ship_cutoff_changes_outcome_check"
  end

  create_table "ship_event_grants", force: :cascade do |t|
    t.bigint "ship_event_id", null: false
    t.bigint "user_id", null: false
    t.bigint "granted_by_id"
    t.string "note", limit: 200
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["granted_by_id"], name: "index_ship_event_grants_on_granted_by_id"
    t.index ["ship_event_id", "user_id"], name: "index_ship_event_grants_on_ship_event_id_and_user_id", unique: true
    t.index ["user_id"], name: "index_ship_event_grants_on_user_id"
  end

  create_table "ship_events", force: :cascade do |t|
    t.string "key", limit: 40, null: false
    t.string "name", limit: 80, null: false
    t.datetime "starts_at", null: false
    t.datetime "ends_at", null: false
    t.integer "goal_seconds", default: 18000, null: false
    t.string "prize_key", limit: 60, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_ship_events_on_key", unique: true
    t.check_constraint "ends_at > starts_at", name: "ship_events_window_check"
    t.check_constraint "goal_seconds > 0 AND goal_seconds <= 3600000", name: "ship_events_goal_check"
    t.check_constraint "key::text ~ '^[a-z0-9_]{1,40}$'::text", name: "ship_events_key_check"
  end

  create_table "ship_images", force: :cascade do |t|
    t.bigint "ship_id", null: false
    t.bigint "user_id", null: false
    t.integer "position", null: false
    t.binary "content"
    t.integer "width", null: false
    t.integer "height", null: false
    t.integer "byte_size", null: false
    t.string "sha256", limit: 64, null: false
    t.string "alt", limit: 140
    t.datetime "created_at", null: false
    t.string "storage_key", limit: 120
    t.string "storage_content_type", limit: 40
    t.datetime "hack_club_consent_at"
    t.boolean "staff_added", default: false, null: false
    t.boolean "staff_removed", default: false, null: false
    t.integer "staff_position"
    t.binary "thumb"
    t.index ["ship_id", "sha256"], name: "index_ship_images_on_ship_id_and_sha256", unique: true
    t.index ["storage_key"], name: "index_ship_images_on_storage_key", unique: true, where: "(storage_key IS NOT NULL)"
    t.index ["user_id"], name: "index_ship_images_on_user_id"
    t.check_constraint "(storage_key IS NULL) = (storage_content_type IS NULL) AND (storage_key IS NULL OR storage_key::text ~ '^images/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.webp$'::text AND storage_content_type::text = 'image/webp'::text)", name: "ship_images_storage_key_check"
    t.check_constraint "\"position\" >= 1 AND \"position\" <= 5", name: "ship_images_position_check"
    t.check_constraint "alt IS NULL OR char_length(alt::text) <= 140", name: "ship_images_alt_check"
    t.check_constraint "byte_size >= 1 AND byte_size <= 5000000", name: "ship_images_byte_size_check"
    t.check_constraint "content IS NOT NULL OR storage_key IS NOT NULL", name: "ship_images_stored_somewhere_check"
    t.check_constraint "octet_length(content) = byte_size", name: "ship_images_content_size_check"
    t.check_constraint "sha256::text ~ '^[0-9a-f]{64}$'::text", name: "ship_images_sha256_check"
    t.check_constraint "width > 0 AND height > 0", name: "ship_images_dimensions_check"
    t.unique_constraint ["ship_id", "position"], deferrable: :immediate, name: "ship_images_ship_id_position_key"
  end

  create_table "ship_lapse_splits", force: :cascade do |t|
    t.bigint "ship_id", null: false
    t.string "timelapse_id", null: false
    t.integer "length_seconds", null: false
    t.jsonb "segments", default: [], null: false
    t.jsonb "seen", default: [], null: false
    t.jsonb "afk"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ship_id", "timelapse_id"], name: "index_ship_lapse_splits_on_ship_id_and_timelapse_id", unique: true
    t.index ["ship_id"], name: "index_ship_lapse_splits_on_ship_id"
    t.check_constraint "length_seconds >= 0", name: "ship_lapse_splits_length_check"
  end

  create_table "ship_quests", force: :cascade do |t|
    t.bigint "ship_id", null: false
    t.bigint "quest_id", null: false
    t.bigint "user_id", null: false
    t.datetime "confirmed_at"
    t.bigint "coin_transaction_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "note"
    t.datetime "carry_dropped_at"
    t.index ["coin_transaction_id"], name: "index_ship_quests_on_coin_transaction_id"
    t.index ["quest_id"], name: "index_ship_quests_on_quest_id"
    t.index ["ship_id", "quest_id"], name: "index_ship_quests_on_ship_id_and_quest_id", unique: true
    t.index ["ship_id"], name: "index_ship_quests_on_ship_id"
    t.index ["user_id", "quest_id"], name: "index_ship_quests_one_confirmed_per_user", unique: true, where: "(confirmed_at IS NOT NULL)"
    t.index ["user_id"], name: "index_ship_quests_on_user_id"
    t.check_constraint "coin_transaction_id IS NULL OR confirmed_at IS NOT NULL", name: "ship_quests_paid_means_confirmed_check"
  end

  create_table "ships", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "project_id", null: false
    t.string "status", default: "draft", null: false
    t.text "description"
    t.string "repo_url"
    t.string "demo_url"
    t.integer "coded_seconds", null: false
    t.date "window_start_date", null: false
    t.date "window_end_date", null: false
    t.jsonb "daily_seconds", default: {}, null: false
    t.integer "approved_seconds"
    t.bigint "reviewer_id"
    t.datetime "reviewed_at"
    t.string "rejection_reason", limit: 4000
    t.string "payout_note", limit: 300
    t.datetime "submitted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "hackatime_projects", default: [], null: false, array: true
    t.boolean "tutorial_based"
    t.text "made_it_own"
    t.string "tutorial_url"
    t.bigint "boss_id"
    t.integer "damage_multiplier_milli", default: 1000, null: false
    t.boolean "hours_spent", default: false, null: false
    t.bigint "claimed_by_id"
    t.datetime "claimed_at"
    t.text "technical_features"
    t.jsonb "review_draft", default: {}, null: false
    t.datetime "review_draft_updated_at"
    t.bigint "review_draft_updated_by_id"
    t.jsonb "approval_overrides", default: {}, null: false
    t.jsonb "review_record", default: {}, null: false
    t.string "approved_hours_reason", limit: 800
    t.bigint "ai_coding_seconds"
    t.decimal "reviewer_ai_hours", precision: 6, scale: 2
    t.string "reviewer_ai_reason", limit: 1000
    t.bigint "art_seconds"
    t.bigint "lapse_seconds"
    t.jsonb "snapshot_edits", default: {}, null: false
    t.decimal "reviewer_art_hours", precision: 6, scale: 2
    t.decimal "reviewer_lapse_hours", precision: 6, scale: 2
    t.decimal "reviewer_lapse_coding_hours", precision: 6, scale: 2
    t.jsonb "review_todos", default: [], null: false
    t.jsonb "todos_done", default: [], null: false
    t.jsonb "confirmations", default: {}, null: false
    t.boolean "boss_counted", default: false, null: false
    t.integer "boss_hit_seconds", default: 0, null: false
    t.string "approval_message", limit: 700
    t.jsonb "next_time_todos", default: [], null: false
    t.index ["boss_id", "status"], name: "index_ships_on_boss_id_and_status", where: "((status)::text = ANY (ARRAY[('submitted'::character varying)::text, ('approved'::character varying)::text]))"
    t.index ["claimed_by_id"], name: "index_ships_on_claimed_by_id", where: "(claimed_by_id IS NOT NULL)"
    t.index ["project_id"], name: "index_ships_on_project_id"
    t.index ["project_id"], name: "index_ships_one_draft_per_project", unique: true, where: "((status)::text = 'draft'::text)"
    t.index ["reviewer_id"], name: "index_ships_on_reviewer_id"
    t.index ["status", "submitted_at"], name: "index_ships_on_status_and_submitted_at"
    t.index ["user_id", "created_at"], name: "index_ships_on_user_id_and_created_at"
    t.check_constraint "(status::text <> ALL (ARRAY['approved'::character varying::text, 'rejected'::character varying::text, 'changes_needed'::character varying::text])) OR reviewed_at IS NOT NULL", name: "ships_reviewed_at_check"
    t.check_constraint "(status::text = 'approved'::text) = (approved_seconds IS NOT NULL)", name: "ships_approved_seconds_presence_check"
    t.check_constraint "(status::text = ANY (ARRAY['draft'::character varying, 'withdrawn'::character varying]::text[])) OR description IS NOT NULL AND char_length(btrim(description)) >= 1", name: "ships_description_required_check"
    t.check_constraint "(status::text = ANY (ARRAY['draft'::character varying, 'withdrawn'::character varying]::text[])) OR repo_url IS NOT NULL", name: "ships_repo_required_check"
    t.check_constraint "(status::text = ANY (ARRAY['rejected'::character varying::text, 'changes_needed'::character varying::text])) = (rejection_reason IS NOT NULL)", name: "ships_rejection_reason_presence_check"
    t.check_constraint "NOT boss_counted OR status::text = 'changes_needed'::text", name: "ships_boss_counted_check"
    t.check_constraint "NOT hours_spent OR (status::text = ANY (ARRAY['rejected'::character varying::text, 'changes_needed'::character varying::text]))", name: "ships_hours_spent_rejected_check"
    t.check_constraint "approval_message IS NULL OR status::text = 'approved'::text AND char_length(btrim(approval_message::text)) >= 1", name: "ships_approval_message_check"
    t.check_constraint "approved_seconds IS NULL OR approved_seconds > 0 AND approved_seconds <= coded_seconds", name: "ships_approved_seconds_range_check"
    t.check_constraint "boss_hit_seconds >= 0", name: "ships_boss_hit_seconds_check"
    t.check_constraint "coded_seconds > 0", name: "ships_coded_seconds_check"
    t.check_constraint "damage_multiplier_milli >= 1 AND damage_multiplier_milli <= 101000000", name: "ships_damage_multiplier_check"
    t.check_constraint "demo_url IS NULL OR char_length(demo_url::text) <= 300 AND demo_url::text ~ '^https://[^[:space:]/?\#@]+([/?#][^[:space:]]*)?$'::text", name: "ships_demo_url_check"
    t.check_constraint "description IS NULL OR char_length(description) <= 1000", name: "ships_description_length_check"
    t.check_constraint "jsonb_typeof(daily_seconds) = 'object'::text", name: "ships_daily_seconds_check"
    t.check_constraint "jsonb_typeof(next_time_todos) = 'array'::text", name: "ships_next_time_todos_check"
    t.check_constraint "jsonb_typeof(review_todos) = 'array'::text", name: "ships_review_todos_check"
    t.check_constraint "made_it_own IS NULL OR char_length(made_it_own) <= 1000", name: "ships_made_it_own_length_check"
    t.check_constraint "next_time_todos = '[]'::jsonb OR status::text = 'approved'::text", name: "ships_next_time_todos_approved_check"
    t.check_constraint "payout_note IS NULL OR status::text = 'approved'::text", name: "ships_payout_note_check"
    t.check_constraint "rejection_reason IS NULL OR char_length(btrim(rejection_reason::text)) >= 1", name: "ships_rejection_reason_blank_check"
    t.check_constraint "repo_url IS NULL OR char_length(repo_url::text) <= 300 AND (repo_url::text ~ '^https://github\\.com/[a-z0-9-]{1,39}/(?!\\.+$)[a-z0-9._-]{1,100}$'::text OR repo_url::text !~ '^https://([a-z0-9-]+\\.)*github\\.com(/|$)'::text AND repo_url::text ~ '^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+(/[A-Za-z0-9._~-]+){2,6}$'::text)", name: "ships_repo_url_check"
    t.check_constraint "status::text <> 'rejected'::text OR char_length(rejection_reason::text) <= 1000", name: "ships_rejected_reason_length_check"
    t.check_constraint "status::text = 'draft'::text OR submitted_at IS NOT NULL", name: "ships_submitted_at_check"
    t.check_constraint "status::text = ANY (ARRAY['draft'::character varying::text, 'submitted'::character varying::text, 'approved'::character varying::text, 'rejected'::character varying::text, 'changes_needed'::character varying::text, 'withdrawn'::character varying::text])", name: "ships_status_check"
    t.check_constraint "tutorial_based IS NOT TRUE OR (status::text <> ALL (ARRAY['submitted'::character varying::text, 'approved'::character varying::text, 'rejected'::character varying::text, 'changes_needed'::character varying::text])) OR made_it_own IS NOT NULL AND char_length(btrim(made_it_own)) >= 1", name: "ships_made_it_own_required_check"
    t.check_constraint "tutorial_based IS TRUE OR made_it_own IS NULL AND tutorial_url IS NULL", name: "ships_tutorial_fields_need_yes_check"
    t.check_constraint "tutorial_url IS NULL OR char_length(tutorial_url::text) <= 300 AND tutorial_url::text ~ '^https://[^[:space:]/?\#@]+([/?#][^[:space:]]*)?$'::text", name: "ships_tutorial_url_check"
    t.check_constraint "window_end_date >= window_start_date", name: "ships_window_dates_check"
  end

  create_table "shop_item_costs", force: :cascade do |t|
    t.bigint "shop_item_id", null: false
    t.string "region", limit: 3, null: false
    t.integer "cost_cents", null: false
    t.string "store", limit: 120, default: "", null: false
    t.string "note", limit: 200, default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["shop_item_id", "region"], name: "index_shop_item_costs_on_shop_item_id_and_region", unique: true
    t.check_constraint "cost_cents >= 1 AND cost_cents <= 1000000", name: "shop_item_costs_cost_check"
    t.check_constraint "region::text = ANY (ARRAY['US'::character varying::text, 'CA'::character varying::text, 'UK'::character varying::text, 'EU'::character varying::text, 'AU'::character varying::text, 'IN'::character varying::text, 'ROW'::character varying::text])", name: "shop_item_costs_region_check"
  end

  create_table "shop_items", force: :cascade do |t|
    t.string "key", limit: 60, null: false
    t.string "name", limit: 60, null: false
    t.string "description", limit: 200, default: "", null: false
    t.string "emoji", limit: 8
    t.integer "coins", null: false
    t.string "tier", default: "shop", null: false
    t.string "kind", default: "regular", null: false
    t.integer "position", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.binary "image_content"
    t.integer "image_width"
    t.integer "image_height"
    t.integer "image_byte_size"
    t.string "image_sha256", limit: 64
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "requires_shipping", default: true, null: false
    t.string "image_storage_key", limit: 120
    t.string "image_storage_content_type", limit: 40
    t.string "ships_to", array: true
    t.boolean "higher_value", default: false, null: false
    t.integer "was_coins"
    t.string "blocked_countries", array: true
    t.index ["active", "position"], name: "index_shop_items_on_active_and_position"
    t.index ["id", "kind"], name: "index_shop_items_on_id_and_kind", unique: true
    t.index ["image_storage_key"], name: "index_shop_items_on_image_storage_key", unique: true, where: "(image_storage_key IS NOT NULL)"
    t.index ["key"], name: "index_shop_items_on_key", unique: true
    t.index ["kind"], name: "index_shop_items_one_free_signup", unique: true, where: "((kind)::text = 'free_signup'::text)"
    t.check_constraint "(image_storage_key IS NULL) = (image_storage_content_type IS NULL) AND (image_storage_key IS NULL OR image_storage_key::text ~ '^images/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.webp$'::text AND image_storage_content_type::text = 'image/webp'::text)", name: "shop_items_image_storage_key_check"
    t.check_constraint "(kind::text = ANY (ARRAY['free_signup'::character varying::text, 'event'::character varying::text])) AND coins = 0 OR kind::text = 'regular'::text AND coins > 0", name: "shop_items_kind_coins_check"
    t.check_constraint "\"position\" >= 0", name: "shop_items_position_check"
    t.check_constraint "blocked_countries IS NULL OR array_to_string(blocked_countries, ','::text) ~ '^([A-Z]{2}(,[A-Z]{2})*)?$'::text", name: "shop_items_blocked_countries_check"
    t.check_constraint "char_length(btrim(name::text)) >= 1 AND char_length(btrim(name::text)) <= 60", name: "shop_items_name_check"
    t.check_constraint "char_length(description::text) <= 200", name: "shop_items_description_check"
    t.check_constraint "coins >= 0", name: "shop_items_coins_check"
    t.check_constraint "emoji IS NULL OR char_length(emoji::text) >= 1 AND char_length(emoji::text) <= 8", name: "shop_items_emoji_check"
    t.check_constraint "image_content IS NULL AND image_storage_key IS NULL AND image_width IS NULL AND image_height IS NULL AND image_byte_size IS NULL AND image_sha256 IS NULL OR (image_content IS NOT NULL OR image_storage_key IS NOT NULL) AND image_width > 0 AND image_height > 0 AND image_byte_size >= 1 AND image_byte_size <= 5000000 AND image_sha256::text ~ '^[0-9a-f]{64}$'::text AND (image_content IS NULL OR octet_length(image_content) = image_byte_size AND SUBSTRING(image_content FROM 1 FOR 4) = '\\x52494646'::bytea AND SUBSTRING(image_content FROM 9 FOR 4) = '\\x57454250'::bytea)", name: "shop_items_image_check"
    t.check_constraint "key::text ~ '^[a-z0-9_]{1,60}$'::text", name: "shop_items_key_check"
    t.check_constraint "kind::text = ANY (ARRAY['regular'::character varying::text, 'free_signup'::character varying::text, 'event'::character varying::text])", name: "shop_items_kind_check"
    t.check_constraint "ships_to IS NULL OR array_to_string(ships_to, ','::text) ~ '^([A-Z]{2}(,[A-Z]{2})*)?$'::text", name: "shop_items_ships_to_check"
    t.check_constraint "tier::text = ANY (ARRAY['daily'::character varying::text, 'weekly'::character varying::text, 'shop'::character varying::text])", name: "shop_items_tier_check"
    t.check_constraint "was_coins IS NULL OR kind::text = 'regular'::text AND was_coins > coins", name: "shop_items_was_coins_check"
  end

  create_table "shop_option_groups", force: :cascade do |t|
    t.bigint "shop_item_id", null: false
    t.string "shop_item_kind", default: "regular", null: false
    t.string "key", limit: 40, null: false
    t.string "label", limit: 40, null: false
    t.integer "position", default: 0, null: false
    t.boolean "required", default: false, null: false
    t.boolean "active", default: true, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "shop_item_id, lower((label)::text)", name: "index_shop_option_groups_active_label", unique: true, where: "active"
    t.index ["shop_item_id", "active", "position"], name: "index_shop_option_groups_on_item_active_position"
    t.index ["shop_item_id", "key"], name: "index_shop_option_groups_on_shop_item_id_and_key", unique: true
    t.check_constraint "\"position\" >= 0 AND \"position\" <= 100000", name: "shop_option_groups_position_check"
    t.check_constraint "char_length(btrim(label::text)) >= 1 AND char_length(btrim(label::text)) <= 40 AND label::text !~ '[[:cntrl:]]'::text", name: "shop_option_groups_label_check"
    t.check_constraint "key::text ~ '^[a-z0-9_]{1,40}$'::text", name: "shop_option_groups_key_check"
    t.check_constraint "shop_item_kind::text = 'regular'::text", name: "shop_option_groups_regular_item_check"
  end

  create_table "shop_options", force: :cascade do |t|
    t.bigint "shop_option_group_id", null: false
    t.string "key", limit: 40, null: false
    t.string "label", limit: 40, null: false
    t.integer "coins_delta", default: 0, null: false
    t.integer "position", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "extra_cost_cents", default: 0, null: false
    t.integer "was_coins_delta"
    t.binary "image_content"
    t.integer "image_width"
    t.integer "image_height"
    t.integer "image_byte_size"
    t.string "image_sha256", limit: 64
    t.string "image_storage_key", limit: 120
    t.string "image_storage_content_type", limit: 40
    t.index "shop_option_group_id, lower((label)::text)", name: "index_shop_options_active_label", unique: true, where: "active"
    t.index ["id", "shop_option_group_id"], name: "index_shop_options_on_id_and_shop_option_group_id", unique: true
    t.index ["image_storage_key"], name: "index_shop_options_on_image_storage_key", unique: true, where: "(image_storage_key IS NOT NULL)"
    t.index ["shop_option_group_id", "active", "position"], name: "index_shop_options_on_group_active_position"
    t.index ["shop_option_group_id", "key"], name: "index_shop_options_on_shop_option_group_id_and_key", unique: true
    t.check_constraint "(image_storage_key IS NULL) = (image_storage_content_type IS NULL) AND (image_storage_key IS NULL OR image_storage_key::text ~ '^images/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.webp$'::text AND image_storage_content_type::text = 'image/webp'::text)", name: "shop_options_image_storage_key_check"
    t.check_constraint "\"position\" >= 0 AND \"position\" <= 100000", name: "shop_options_position_check"
    t.check_constraint "char_length(btrim(label::text)) >= 1 AND char_length(btrim(label::text)) <= 40 AND label::text !~ '[[:cntrl:]]'::text", name: "shop_options_label_check"
    t.check_constraint "coins_delta >= 0 AND coins_delta <= 1000000", name: "shop_options_coins_delta_check"
    t.check_constraint "extra_cost_cents >= 0 AND extra_cost_cents <= 1000000", name: "shop_options_extra_cost_cents_check"
    t.check_constraint "image_content IS NULL AND image_storage_key IS NULL AND image_width IS NULL AND image_height IS NULL AND image_byte_size IS NULL AND image_sha256 IS NULL OR (image_content IS NOT NULL OR image_storage_key IS NOT NULL) AND image_width > 0 AND image_height > 0 AND image_byte_size >= 1 AND image_byte_size <= 5000000 AND image_sha256::text ~ '^[0-9a-f]{64}$'::text AND (image_content IS NULL OR octet_length(image_content) = image_byte_size AND SUBSTRING(image_content FROM 1 FOR 4) = '\\x52494646'::bytea AND SUBSTRING(image_content FROM 9 FOR 4) = '\\x57454250'::bytea)", name: "shop_options_image_check"
    t.check_constraint "key::text ~ '^[a-z0-9_]{1,40}$'::text", name: "shop_options_key_check"
    t.check_constraint "was_coins_delta IS NULL OR was_coins_delta > coins_delta AND was_coins_delta <= 1000000", name: "shop_options_was_coins_delta_check"
  end

  create_table "short_links", force: :cascade do |t|
    t.string "slug", limit: 32, null: false
    t.string "utm_source", limit: 32, null: false
    t.string "utm_medium", limit: 32, null: false
    t.string "utm_campaign", limit: 40, null: false
    t.string "utm_content", limit: 60
    t.string "utm_term", limit: 60
    t.string "destination_path", limit: 120, default: "/", null: false
    t.boolean "active", default: true, null: false
    t.integer "clicks_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["slug"], name: "index_short_links_on_slug", unique: true
    t.check_constraint "slug::text ~ '^[a-z0-9][a-z0-9-]{0,31}$'::text", name: "short_links_slug_check"
  end

  create_table "signup_leads", force: :cascade do |t|
    t.string "email", limit: 254, null: false
    t.string "source", limit: 40, default: "landing_hero", null: false
    t.datetime "first_seen_at", null: false
    t.datetime "last_seen_at", null: false
    t.datetime "converted_at"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_signup_leads_on_email", unique: true
    t.index ["user_id"], name: "index_signup_leads_on_user_id"
    t.check_constraint "email::text = lower(email::text)", name: "signup_leads_email_lower_check"
  end

  create_table "slack_profiles", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.boolean "use_name", default: true, null: false
    t.boolean "use_picture", default: true, null: false
    t.string "display_name", limit: 30
    t.binary "picture"
    t.string "picture_sha256", limit: 64
    t.integer "picture_bytes"
    t.string "status", limit: 20, default: "pending", null: false
    t.integer "failure_count", default: 0, null: false
    t.datetime "fetched_at"
    t.datetime "next_attempt_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "picture_storage_key", limit: 120
    t.string "picture_storage_content_type", limit: 40
    t.index ["picture_storage_key"], name: "index_slack_profiles_on_picture_storage_key", unique: true, where: "(picture_storage_key IS NOT NULL)"
    t.index ["user_id"], name: "index_slack_profiles_on_user_id", unique: true
    t.check_constraint "(picture_sha256 IS NULL) = (picture IS NULL AND picture_storage_key IS NULL)", name: "slack_profiles_picture_pair_check"
    t.check_constraint "(picture_storage_key IS NULL) = (picture_storage_content_type IS NULL) AND (picture_storage_key IS NULL OR picture_storage_key::text ~ '^images/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.webp$'::text AND picture_storage_content_type::text = 'image/webp'::text) AND (picture_storage_key IS NULL OR picture_bytes IS NOT NULL)", name: "slack_profiles_picture_storage_key_check"
    t.check_constraint "picture_bytes IS NULL OR picture_bytes >= 1 AND picture_bytes <= 100000", name: "slack_profiles_picture_bytes_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'ok'::character varying::text, 'no_picture'::character varying::text, 'missing_scope'::character varying::text, 'invalid_auth'::character varying::text, 'not_found'::character varying::text, 'no_token'::character varying::text, 'ratelimited'::character varying::text, 'error'::character varying::text])", name: "slack_profiles_status_check"
  end

  create_table "solid_queue_batch_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.bigint "batch_id", null: false
    t.datetime "created_at", null: false
    t.index ["batch_id"], name: "index_solid_queue_batch_executions_on_batch_id"
    t.index ["job_id"], name: "index_solid_queue_batch_executions_on_job_id", unique: true
  end

  create_table "solid_queue_batches", force: :cascade do |t|
    t.string "active_job_batch_id"
    t.string "description"
    t.text "on_finish"
    t.text "on_success"
    t.text "on_failure"
    t.text "metadata"
    t.integer "total_jobs", default: 0, null: false
    t.integer "completed_jobs", default: 0, null: false
    t.integer "failed_jobs", default: 0, null: false
    t.datetime "enqueued_at"
    t.datetime "finished_at"
    t.datetime "failed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active_job_batch_id"], name: "index_solid_queue_batches_on_active_job_batch_id", unique: true
    t.index ["finished_at"], name: "index_solid_queue_batches_on_finished_at"
  end

  create_table "solid_queue_blocked_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.string "concurrency_key", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["concurrency_key", "priority", "job_id"], name: "index_solid_queue_blocked_executions_for_release"
    t.index ["expires_at", "concurrency_key"], name: "index_solid_queue_blocked_executions_for_maintenance"
    t.index ["job_id"], name: "index_solid_queue_blocked_executions_on_job_id", unique: true
  end

  create_table "solid_queue_claimed_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.bigint "process_id"
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_claimed_executions_on_job_id", unique: true
    t.index ["process_id", "job_id"], name: "index_solid_queue_claimed_executions_on_process_id_and_job_id"
  end

  create_table "solid_queue_failed_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.text "error"
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_failed_executions_on_job_id", unique: true
  end

  create_table "solid_queue_jobs", force: :cascade do |t|
    t.string "queue_name", null: false
    t.string "class_name", null: false
    t.text "arguments"
    t.integer "priority", default: 0, null: false
    t.string "active_job_id"
    t.datetime "scheduled_at"
    t.datetime "finished_at"
    t.string "concurrency_key"
    t.bigint "batch_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active_job_id"], name: "index_solid_queue_jobs_on_active_job_id"
    t.index ["batch_id"], name: "index_solid_queue_jobs_on_batch_id"
    t.index ["class_name"], name: "index_solid_queue_jobs_on_class_name"
    t.index ["finished_at"], name: "index_solid_queue_jobs_on_finished_at"
    t.index ["queue_name", "finished_at"], name: "index_solid_queue_jobs_for_filtering"
    t.index ["scheduled_at", "finished_at"], name: "index_solid_queue_jobs_for_alerting"
  end

  create_table "solid_queue_pauses", force: :cascade do |t|
    t.string "queue_name", null: false
    t.datetime "created_at", null: false
    t.index ["queue_name"], name: "index_solid_queue_pauses_on_queue_name", unique: true
  end

  create_table "solid_queue_processes", force: :cascade do |t|
    t.string "kind", null: false
    t.datetime "last_heartbeat_at", null: false
    t.bigint "supervisor_id"
    t.integer "pid", null: false
    t.string "hostname"
    t.text "metadata"
    t.string "name", null: false
    t.datetime "created_at", null: false
    t.index ["last_heartbeat_at"], name: "index_solid_queue_processes_on_last_heartbeat_at"
    t.index ["name", "supervisor_id"], name: "index_solid_queue_processes_on_name_and_supervisor_id", unique: true
    t.index ["supervisor_id"], name: "index_solid_queue_processes_on_supervisor_id"
  end

  create_table "solid_queue_ready_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_ready_executions_on_job_id", unique: true
    t.index ["priority", "job_id"], name: "index_solid_queue_poll_all"
    t.index ["queue_name", "priority", "job_id"], name: "index_solid_queue_poll_by_queue"
  end

  create_table "solid_queue_recurring_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "task_key", null: false
    t.datetime "run_at", null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_recurring_executions_on_job_id", unique: true
    t.index ["task_key", "run_at"], name: "index_solid_queue_recurring_executions_on_task_key_and_run_at", unique: true
  end

  create_table "solid_queue_recurring_tasks", force: :cascade do |t|
    t.string "key", null: false
    t.string "schedule", null: false
    t.string "command", limit: 2048
    t.string "class_name"
    t.text "arguments"
    t.string "queue_name"
    t.integer "priority", default: 0
    t.boolean "static", default: true, null: false
    t.text "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_solid_queue_recurring_tasks_on_key", unique: true
    t.index ["static"], name: "index_solid_queue_recurring_tasks_on_static"
  end

  create_table "solid_queue_scheduled_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.datetime "scheduled_at", null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_scheduled_executions_on_job_id", unique: true
    t.index ["scheduled_at", "priority", "job_id"], name: "index_solid_queue_dispatch_all"
  end

  create_table "solid_queue_semaphores", force: :cascade do |t|
    t.string "key", null: false
    t.integer "value", default: 1, null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "index_solid_queue_semaphores_on_expires_at"
    t.index ["key", "value"], name: "index_solid_queue_semaphores_on_key_and_value"
    t.index ["key"], name: "index_solid_queue_semaphores_on_key", unique: true
  end

  create_table "team_cooldowns", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.datetime "left_at", null: false
    t.index ["user_id"], name: "index_team_cooldowns_on_user_id", unique: true
  end

  create_table "team_join_requests", force: :cascade do |t|
    t.bigint "team_id", null: false
    t.bigint "user_id", null: false
    t.string "token", limit: 32, null: false
    t.string "status", limit: 12, default: "pending", null: false
    t.bigint "decided_by_id"
    t.datetime "decided_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["decided_by_id"], name: "index_team_join_requests_on_decided_by_id"
    t.index ["team_id", "user_id"], name: "index_team_join_requests_one_pending", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["team_id"], name: "index_team_join_requests_on_team_id"
    t.index ["token"], name: "index_team_join_requests_on_token", unique: true
    t.index ["user_id"], name: "index_team_join_requests_on_user_id"
    t.check_constraint "char_length(token::text) >= 16 AND char_length(token::text) <= 32", name: "team_join_requests_token_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'declined'::character varying::text])", name: "team_join_requests_status_check"
  end

  create_table "team_memberships", force: :cascade do |t|
    t.bigint "team_id", null: false
    t.bigint "user_id", null: false
    t.datetime "joined_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["team_id"], name: "index_team_memberships_on_team_id"
    t.index ["user_id"], name: "index_team_memberships_on_user_id", unique: true
  end

  create_table "team_payouts", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "ship_id", null: false
    t.bigint "team_id"
    t.integer "coins", default: 0, null: false
    t.integer "matched_days", default: 0, null: false
    t.datetime "created_at", null: false
    t.index ["ship_id"], name: "index_team_payouts_on_ship_id", unique: true
    t.index ["team_id"], name: "index_team_payouts_on_team_id"
    t.index ["user_id"], name: "index_team_payouts_on_user_id"
    t.check_constraint "coins >= 0 AND matched_days >= 0", name: "team_payouts_amounts_check"
  end

  create_table "teams", force: :cascade do |t|
    t.string "name", limit: 40
    t.string "invite_token", limit: 32, null: false
    t.datetime "invite_expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["invite_token"], name: "index_teams_on_invite_token", unique: true
    t.check_constraint "char_length(invite_token::text) >= 16 AND char_length(invite_token::text) <= 32", name: "teams_invite_token_check"
    t.check_constraint "name IS NULL OR char_length(name::text) >= 1 AND char_length(name::text) <= 40", name: "teams_name_check"
  end

  create_table "throttle_counters", primary_key: "key", id: { type: :string, limit: 255 }, force: :cascade do |t|
    t.integer "count", null: false
    t.datetime "expires_at", null: false
    t.index ["expires_at"], name: "index_throttle_counters_on_expires_at"
  end

  create_table "unified_airtable_pushes", force: :cascade do |t|
    t.bigint "ship_id", null: false
    t.string "status", default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "next_attempt_at", null: false
    t.datetime "in_flight_at"
    t.datetime "create_attempted_at"
    t.integer "refusals", default: 0, null: false
    t.datetime "first_refused_at"
    t.datetime "awaiting_since"
    t.string "airtable_record_id", limit: 20
    t.string "last_error_code", limit: 40
    t.datetime "pushed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["airtable_record_id"], name: "index_unified_airtable_pushes_on_airtable_record_id", unique: true, where: "(airtable_record_id IS NOT NULL)"
    t.index ["ship_id"], name: "index_unified_airtable_pushes_on_ship_id", unique: true
    t.index ["status", "next_attempt_at"], name: "index_unified_airtable_pushes_on_status_and_next_attempt_at"
    t.check_constraint "(status::text = 'awaiting_signin'::text) <= (awaiting_since IS NOT NULL)", name: "unified_airtable_pushes_awaiting_check"
    t.check_constraint "(status::text = 'pushed'::text) = (pushed_at IS NOT NULL)", name: "unified_airtable_pushes_pushed_check"
    t.check_constraint "airtable_record_id IS NULL OR airtable_record_id::text ~ '^rec[A-Za-z0-9]{14}$'::text", name: "unified_airtable_pushes_record_id_check"
    t.check_constraint "attempts >= 0 AND attempts <= 10", name: "unified_airtable_pushes_attempts_check"
    t.check_constraint "last_error_code IS NULL OR last_error_code::text ~ '^[a-z0-9_]{1,40}$'::text", name: "unified_airtable_pushes_error_code_check"
    t.check_constraint "refusals >= 0 AND refusals <= 100 AND (refusals = 0) = (first_refused_at IS NULL)", name: "unified_airtable_pushes_refusals_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'pushed'::character varying::text, 'failed'::character varying::text, 'skipped'::character varying::text, 'needs_review'::character varying::text, 'awaiting_signin'::character varying::text, 'awaiting_eligibility'::character varying::text])", name: "unified_airtable_pushes_status_check"
  end

  create_table "user_notes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "author_id"
    t.string "body", limit: 500, null: false
    t.datetime "created_at", null: false
    t.index ["author_id"], name: "index_user_notes_on_author_id"
    t.index ["user_id", "created_at"], name: "index_user_notes_on_user_id_and_created_at"
    t.check_constraint "char_length(btrim(body::text)) >= 1", name: "user_notes_body_present_check"
  end

  create_table "users", force: :cascade do |t|
    t.string "hca_uid", null: false
    t.string "email"
    t.string "display_name"
    t.string "slack_id"
    t.string "verification_status", default: "needs_submission", null: false
    t.boolean "ysws_eligible", default: false, null: false
    t.string "referral_source"
    t.string "prize_key"
    t.string "project_kind"
    t.text "project_idea"
    t.integer "coding_days", default: 0, null: false
    t.string "coding_time"
    t.string "time_zone"
    t.integer "onboarding_step", default: 0, null: false
    t.datetime "onboarded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.date "signed_up_on", null: false
    t.datetime "email_opted_out_at"
    t.string "email_unsubscribe_nonce", default: -> { "(gen_random_uuid())::text" }, null: false
    t.datetime "verification_checked_at", default: -> { "CURRENT_TIMESTAMP" }, null: false
    t.jsonb "coding_times", default: {}, null: false
    t.integer "pace_minutes"
    t.string "heard_about", limit: 500
    t.string "profile_name", limit: 30
    t.string "public_slug", limit: 12, null: false
    t.boolean "analytics_excluded", default: false, null: false
    t.uuid "analytics_id", default: -> { "gen_random_uuid()" }, null: false
    t.string "guide_choice"
    t.string "coding_experience"
    t.datetime "ysws_import_checked_at"
    t.datetime "github_opt_out_at"
    t.datetime "dashboard_tour_seen_at"
    t.jsonb "prize_options", default: {}, null: false
    t.datetime "dm_muted_at"
    t.datetime "dm_critical_only_at"
    t.datetime "last_signed_in_at"
    t.datetime "loops_synced_at"
    t.string "first_name", limit: 100
    t.string "last_name", limit: 100
    t.datetime "active_project_chosen_at"
    t.boolean "active_choice_unsynced", default: false, null: false
    t.datetime "auto_switched_at"
    t.bigint "auto_switched_from_project_id"
    t.bigint "auto_switched_to_project_id"
    t.string "time_zone_source", limit: 8
    t.string "motivation", limit: 20
    t.index ["analytics_id"], name: "index_users_on_analytics_id", unique: true
    t.index ["hca_uid"], name: "index_users_on_hca_uid", unique: true
    t.index ["loops_synced_at"], name: "index_users_on_loops_synced_at"
    t.index ["public_slug"], name: "index_users_on_public_slug", unique: true, where: "(public_slug IS NOT NULL)"
    t.index ["slack_id"], name: "index_users_on_slack_id"
    t.check_constraint "char_length(project_idea) <= 500", name: "users_project_idea_length_check"
    t.check_constraint "coding_days >= 0 AND coding_days <= 127", name: "users_coding_days_check"
    t.check_constraint "coding_experience IS NULL OR (coding_experience::text = ANY (ARRAY['never'::character varying::text, 'little'::character varying::text, 'few'::character varying::text, 'lots'::character varying::text]))", name: "users_coding_experience_check"
    t.check_constraint "coding_time IS NULL OR coding_time::text ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'::text", name: "users_coding_time_check"
    t.check_constraint "guide_choice IS NULL OR (guide_choice::text = ANY (ARRAY['guide'::character varying::text, 'own'::character varying::text]))", name: "users_guide_choice_check"
    t.check_constraint "jsonb_typeof(coding_times) = 'object'::text", name: "users_coding_times_check"
    t.check_constraint "jsonb_typeof(prize_options) = 'object'::text", name: "users_prize_options_object_check"
    t.check_constraint "octet_length(prize_options::text) <= 600", name: "users_prize_options_size_check"
    t.check_constraint "onboarding_step >= 0 AND onboarding_step <= 6", name: "users_onboarding_step_check"
    t.check_constraint "pace_minutes IS NULL OR (pace_minutes = ANY (ARRAY[15, 30, 45, 60, 90, 120, 180, 240, 300]))", name: "users_pace_minutes_check"
    t.check_constraint "prize_key IS NOT NULL OR prize_options = '{}'::jsonb", name: "users_prize_options_goal_check"
    t.check_constraint "profile_name IS NULL OR char_length(profile_name::text) >= 1 AND char_length(profile_name::text) <= 30", name: "users_profile_name_length_check"
    t.check_constraint "project_kind IS NULL OR (project_kind::text = ANY (ARRAY['game'::character varying::text, 'website'::character varying::text, 'app'::character varying::text, 'tool'::character varying::text, 'hardware'::character varying::text, 'undecided'::character varying::text]))", name: "users_project_kind_check"
    t.check_constraint "time_zone_source::text = ANY (ARRAY['browser'::character varying::text, 'address'::character varying::text, 'chosen'::character varying::text])", name: "users_time_zone_source_check"
    t.check_constraint "verification_status::text = ANY (ARRAY['needs_submission'::character varying::text, 'pending'::character varying::text, 'verified'::character varying::text, 'ineligible'::character varying::text])", name: "users_verification_status_check"
  end

  create_table "week_activities", primary_key: "week_starts_on", id: :date, force: :cascade do |t|
    t.bigint "shipped_seconds", null: false
    t.datetime "created_at", null: false
    t.check_constraint "EXTRACT(dow FROM week_starts_on) = 5::numeric AND shipped_seconds >= 0", name: "week_activities_check"
  end

  create_table "welcome_back_windows", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.date "starts_on", null: false
    t.date "ends_on", null: false
    t.integer "idle_days", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["starts_on"], name: "index_welcome_back_windows_on_starts_on"
    t.index ["user_id", "starts_on"], name: "index_welcome_back_windows_on_user_id_and_starts_on", unique: true
    t.check_constraint "ends_on >= starts_on", name: "welcome_back_windows_dates_check"
    t.check_constraint "idle_days >= 1", name: "welcome_back_windows_idle_days_check"
  end

  create_table "ysws_participants", force: :cascade do |t|
    t.string "ysws", limit: 40, null: false
    t.string "email_digest", limit: 64, null: false
    t.datetime "created_at", null: false
    t.index ["ysws", "email_digest"], name: "index_ysws_participants_on_ysws_and_email_digest", unique: true
    t.check_constraint "email_digest::text ~ '^[0-9a-f]{64}$'::text", name: "ysws_participants_email_digest_check"
  end

  create_table "ysws_ships", force: :cascade do |t|
    t.string "ysws", limit: 40, null: false
    t.string "record_id", limit: 40, null: false
    t.string "email", limit: 254, null: false
    t.string "title", limit: 100, null: false
    t.text "description"
    t.string "code_url", limit: 300
    t.string "playable_url", limit: 300
    t.date "approved_on"
    t.decimal "hours", precision: 7, scale: 2
    t.binary "screenshot"
    t.datetime "screenshot_tried_at"
    t.datetime "synced_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ysws", "email"], name: "index_ysws_ships_on_ysws_and_email"
    t.index ["ysws", "record_id"], name: "index_ysws_ships_on_ysws_and_record_id", unique: true
    t.check_constraint "screenshot IS NULL OR octet_length(screenshot) <= 5000000", name: "ysws_ships_screenshot_size_check"
  end

  add_foreign_key "active_quests", "quests", on_delete: :cascade
  add_foreign_key "active_quests", "users", on_delete: :cascade
  add_foreign_key "address_offers", "users", on_delete: :cascade
  add_foreign_key "admin_audit_events", "users", column: "actor_id", on_delete: :nullify
  add_foreign_key "admin_tokens", "users", on_delete: :cascade
  add_foreign_key "analytics_events", "analytics_visits", column: "visit_id", on_delete: :cascade
  add_foreign_key "analytics_events", "users", on_delete: :cascade
  add_foreign_key "analytics_site_days", "users", on_delete: :cascade
  add_foreign_key "analytics_visits", "users", on_delete: :cascade
  add_foreign_key "bosses", "boss_images", on_delete: :restrict
  add_foreign_key "coin_transactions", "users", on_delete: :cascade
  add_foreign_key "commit_skips", "projects", on_delete: :cascade
  add_foreign_key "commit_skips", "users", on_delete: :cascade
  add_foreign_key "daily_results", "users", on_delete: :cascade
  add_foreign_key "day_marks", "users", on_delete: :cascade
  add_foreign_key "dm_decisions", "users", on_delete: :cascade
  add_foreign_key "dm_messages", "dm_variants", column: "winner_variant_id", on_delete: :nullify
  add_foreign_key "dm_sends", "dm_messages"
  add_foreign_key "dm_sends", "dm_variants", on_delete: :nullify
  add_foreign_key "dm_sends", "users", on_delete: :cascade
  add_foreign_key "dm_variants", "dm_messages", on_delete: :cascade
  add_foreign_key "github_connections", "users", on_delete: :cascade
  add_foreign_key "hackatime_connections", "users", on_delete: :cascade
  add_foreign_key "hackatime_day_windows", "users", on_delete: :cascade
  add_foreign_key "hackatime_links", "projects", column: ["project_id", "user_id"], primary_key: ["id", "user_id"], on_delete: :cascade
  add_foreign_key "hackatime_links", "users", on_delete: :cascade
  add_foreign_key "hackatime_name_floors", "users", on_delete: :cascade
  add_foreign_key "hackatime_name_ranges", "users", on_delete: :cascade
  add_foreign_key "hca_credentials", "users", on_delete: :cascade
  add_foreign_key "hour_entries", "users", on_delete: :cascade
  add_foreign_key "imported_ships", "projects", on_delete: :cascade
  add_foreign_key "imported_ships", "users", on_delete: :cascade
  add_foreign_key "link_suggestions", "projects", on_delete: :cascade
  add_foreign_key "merch_claims", "bosses", on_delete: :cascade
  add_foreign_key "merch_claims", "users", on_delete: :cascade
  add_foreign_key "notification_preferences", "users", on_delete: :cascade
  add_foreign_key "notifications", "users", on_delete: :cascade
  add_foreign_key "nps_airtable_pushes", "nps_responses", on_delete: :cascade
  add_foreign_key "nps_asks", "users", on_delete: :cascade
  add_foreign_key "nps_responses", "analytics_visits", on_delete: :nullify
  add_foreign_key "nps_responses", "users", on_delete: :cascade
  add_foreign_key "nps_states", "users", on_delete: :cascade
  add_foreign_key "order_addresses", "orders", on_delete: :cascade
  add_foreign_key "order_addresses", "users", on_delete: :cascade
  add_foreign_key "order_events", "orders", on_delete: :cascade
  add_foreign_key "order_events", "users", column: "actor_id", on_delete: :nullify
  add_foreign_key "order_option_selections", "orders", on_delete: :cascade
  add_foreign_key "order_option_selections", "shop_option_groups", on_delete: :restrict
  add_foreign_key "order_option_selections", "shop_options", column: ["shop_option_id", "shop_option_group_id"], primary_key: ["id", "shop_option_group_id"], on_delete: :restrict
  add_foreign_key "orders", "users", on_delete: :cascade
  add_foreign_key "plinko_drops", "users", on_delete: :cascade
  add_foreign_key "plinko_players", "users", on_delete: :cascade
  add_foreign_key "project_reviews", "projects", on_delete: :cascade
  add_foreign_key "project_reviews", "users", column: "reviewer_id", on_delete: :nullify
  add_foreign_key "projects", "users", on_delete: :cascade
  add_foreign_key "quest_completions", "coin_transactions", on_delete: :cascade
  add_foreign_key "quest_completions", "quests", on_delete: :cascade
  add_foreign_key "quest_completions", "users", on_delete: :cascade
  add_foreign_key "ship_cutoff_changes", "ships", on_delete: :cascade
  add_foreign_key "ship_cutoff_changes", "users", on_delete: :cascade
  add_foreign_key "ship_event_grants", "ship_events", on_delete: :cascade
  add_foreign_key "ship_event_grants", "users", column: "granted_by_id", on_delete: :nullify
  add_foreign_key "ship_event_grants", "users", on_delete: :cascade
  add_foreign_key "ship_images", "ships", on_delete: :cascade
  add_foreign_key "ship_images", "users", on_delete: :cascade
  add_foreign_key "ship_lapse_splits", "ships", on_delete: :cascade
  add_foreign_key "ship_quests", "coin_transactions", on_delete: :cascade
  add_foreign_key "ship_quests", "quests", on_delete: :cascade
  add_foreign_key "ship_quests", "ships", on_delete: :cascade
  add_foreign_key "ship_quests", "users", on_delete: :cascade
  add_foreign_key "ships", "bosses", on_delete: :restrict
  add_foreign_key "ships", "projects", column: ["project_id", "user_id"], primary_key: ["id", "user_id"], on_delete: :cascade
  add_foreign_key "ships", "users", column: "claimed_by_id", on_delete: :nullify
  add_foreign_key "ships", "users", column: "reviewer_id", on_delete: :nullify
  add_foreign_key "ships", "users", on_delete: :cascade
  add_foreign_key "shop_item_costs", "shop_items", on_delete: :restrict
  add_foreign_key "shop_option_groups", "shop_items", column: ["shop_item_id", "shop_item_kind"], primary_key: ["id", "kind"], on_delete: :restrict
  add_foreign_key "shop_options", "shop_option_groups", on_delete: :restrict
  add_foreign_key "signup_leads", "users", on_delete: :cascade
  add_foreign_key "slack_profiles", "users", on_delete: :cascade
  add_foreign_key "solid_queue_batch_executions", "solid_queue_batches", column: "batch_id", on_delete: :cascade
  add_foreign_key "solid_queue_batch_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_blocked_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_claimed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_failed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_ready_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_recurring_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_scheduled_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "team_cooldowns", "users", on_delete: :cascade
  add_foreign_key "team_join_requests", "teams", on_delete: :cascade
  add_foreign_key "team_join_requests", "users", column: "decided_by_id", on_delete: :cascade
  add_foreign_key "team_join_requests", "users", on_delete: :cascade
  add_foreign_key "team_memberships", "teams", on_delete: :cascade
  add_foreign_key "team_memberships", "users", on_delete: :cascade
  add_foreign_key "team_payouts", "ships", on_delete: :cascade
  add_foreign_key "team_payouts", "teams", on_delete: :nullify
  add_foreign_key "team_payouts", "users", on_delete: :cascade
  add_foreign_key "unified_airtable_pushes", "ships", on_delete: :cascade
  add_foreign_key "user_notes", "users", column: "author_id", on_delete: :nullify
  add_foreign_key "user_notes", "users", on_delete: :cascade
  add_foreign_key "welcome_back_windows", "users", on_delete: :cascade
end
