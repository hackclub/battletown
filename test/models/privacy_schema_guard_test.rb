require "test_helper"
require_relative "../support/every_table_rows"
require_relative "../support/token_revocation_double"

# Guards the data-deletion promise (projects/battletown/specs/privacy-api.md): Privacy::Deleter deletes the users row and relies on the
# database to cascade to everything about that person, and counts what each table lost. So a table that points at
# users must cascade, and a column that looks like it identifies a person must be covered by such a foreign key or be
# listed here, with the reason, as deliberately not personal. A new table that breaks this fails the suite until it
# is handled (add ON DELETE CASCADE, or decide what has to be retained and extend Privacy::Deleter::RETENTION_RULES).
class PrivacySchemaGuardTest < ActiveSupport::TestCase
  include TokenRevocationDouble
  include EveryTableRows

  # Names that suggest a column holds a person's identity.
  PERSONAL_COLUMN = /user_id|slack|email|hca_uid|identity|ident_id|display_name|\bip\b|ip_address|phone|birth|address/

  # "table.column" => why the guard's name match is not a gap. These ARE personal (a shipping address is), but encrypted at rest, and
  # the whole row goes with the person: order_addresses.user_id and address_offers.user_id cascade (the first test above).
  NOT_PERSONAL = {
    "order_addresses.phone_number" => "encrypted; the row cascades from users (order_addresses.user_id) and from the order",
    "order_addresses.hca_address_id" => "an opaque Hack Club Auth address id, not an address; the row cascades from users",
    "ysws_ships.email" => "the Crescent program's own record of the email a ship was approved under: a read-only copy of that Airtable table (YswsImport::Sync), not Battletown data about an account, and rebuilt from Airtable by the sync, so removal belongs at the source",
    "ysws_participants.email_digest" => "a keyed one-way digest (HMAC-SHA256 under a key derived from the app secret) of an address on the program's own participant list; unreadable without the app secret, and not tied to a users row (the person may never sign in). Privacy::Deleter deletes the row whose digest matches the subject's addresses",
    "dm_sends.slack_channel" => "the opaque id of the DM channel Slack put an engine DM in, not a person's identity; the row cascades from users (dm_sends.user_id)",
    "dm_sends.gif_url" => "the public GIPHY address of the picture an engine DM carried, not a person's identity; the row cascades from users (dm_sends.user_id)",
    "dm_sends.slack_ts" => "the timestamp Slack gave an engine DM, not a person's identity; the row cascades from users (dm_sends.user_id)",
    "signup_leads.email" => "the address typed into the landing sign-up box, before any account; Privacy::Deleter deletes every lead whose address matches the subject's accounts or emails (and user_id cascades), so none is left",
    "slack_profiles.display_name" => "the Slack display name of a player who uses it (sanitised, 30 characters); the row cascades from users (slack_profiles.user_id) and is wiped when the choice is turned off"
  }.freeze

  # Foreign keys to users that deliberately do NOT cascade, with the reason: the row is about someone else (the subject
  # of the row is reached through a cascading key), and the key is nulled so the staff member is forgotten.
  NULLIFY_ALLOWED = {
    "ships.reviewer_id" => "the staff member who reviewed a ship; the ship belongs to the teen",
    "ships.claimed_by_id" => "the staff member who has claimed a waiting ship in the review queue (a soft lock); the ship belongs to the teen",
    "admin_audit_events.actor_id" => "the staff member who did it; the trail holds ids and amounts, never another person's identity",
    "project_reviews.reviewer_id" => "the staff member who reviewed a project; the review belongs to the project (and so to the teen)",
    "order_events.actor_id" => "the person who changed the order (a staff member, or the buyer); the history row belongs to the order, which cascades",
    "ship_event_grants.granted_by_id" => "the staff member who gave the sticker by hand; the grant belongs to the person it is for (a cascading key)",
    "user_notes.author_id" => "the staff member who wrote a private note; the note belongs to the person it is about (a cascading key)"
  }.freeze

  # Foreign keys to another user-owned table that deliberately nullify: both rows still go with the person (each cascades from users), but the
  # row must outlive the other one being purged on its own.
  NULLIFY_BETWEEN_OWNED = {
    "nps_responses.analytics_visit_id" => "an NPS answer remembers the visit it came from; a visit purged on its own (an exclusion refresh) must not delete the answer, and both cascade from users"
  }.freeze

  # Tables that are not about a person: the Rails bookkeeping tables and the token ids of this very feature.
  EXEMPT_TABLES = %w[schema_migrations ar_internal_metadata privacy_request_tokens].freeze

  def connection = ActiveRecord::Base.connection

  def app_tables = connection.tables - EXEMPT_TABLES

  def user_foreign_keys(table) = connection.foreign_keys(table).select { |fk| fk.to_table == "users" }

  test "every foreign key to users cascades on delete" do
    referencing = app_tables.flat_map { |table| user_foreign_keys(table) }
    assert_includes referencing.map(&:from_table), "notifications", "the guard found no foreign keys at all"

    referencing.each do |fk|
      if NULLIFY_ALLOWED.key?("#{fk.from_table}.#{fk.column}")
        assert_equal :nullify, fk.on_delete, "#{fk.from_table}.#{fk.column} is listed as nulled on delete"
        next
      end

      assert_equal :cascade, fk.on_delete, "#{fk.from_table}.#{fk.column} references users without ON DELETE CASCADE: a person's data would survive (or block) deletion"
    end
  end

  test "tables that reference a table owned by a user cascade too" do
    owned = app_tables.select { |table| user_foreign_keys(table).any? { |fk| fk.on_delete == :cascade } }
    assert_includes owned, "notifications"
    app_tables.flat_map { |table| connection.foreign_keys(table) }.select { |fk| owned.include?(fk.to_table) }.each do |fk|
      if NULLIFY_BETWEEN_OWNED.key?("#{fk.from_table}.#{fk.column}")
        assert_equal :nullify, fk.on_delete
        next
      end

      assert_equal :cascade, fk.on_delete, "#{fk.from_table}.#{fk.column} references #{fk.to_table} (owned by a user) without ON DELETE CASCADE"
    end
  end

  test "columns that look personal are covered by a cascading foreign key or listed as not personal" do
    offenders = (app_tables - [ "users" ]).flat_map do |table|
      cascading = user_foreign_keys(table).select { |fk| fk.on_delete == :cascade || NULLIFY_ALLOWED.key?("#{fk.from_table}.#{fk.column}") }.map(&:column)
      connection.columns(table).map(&:name).select { |name| name.match?(PERSONAL_COLUMN) }
                .reject { |name| cascading.include?(name) || NOT_PERSONAL.key?("#{table}.#{name}") }.map { |name| "#{table}.#{name}" }
    end

    assert_empty offenders, "These look like personal data but are not a cascading foreign key to users. Make them one, or add them " \
                            "to NOT_PERSONAL with the reason (and handle them in Privacy::Deleter if they must go)"
  end

  test "the users table has the identifiers the subject finder matches on" do
    assert_equal %w[email hca_uid slack_id], (User.column_names & %w[email hca_uid slack_id]).sort
  end

  test "a person's schedule (days, usual time, different times for some days) lives only on the users row, which is deleted whole" do
    holders = app_tables.select { |table| (connection.columns(table).map(&:name) & %w[coding_days coding_time coding_times]).any? }
    assert_equal [ "users" ], holders
    assert_equal %w[coding_days coding_time coding_times], (User.column_names & %w[coding_days coding_time coding_times]).sort
  end

  test "the tutorial answer (free text a teen wrote) lives only on the project and ship rows, which cascade from users and go with the person" do
    holders = app_tables.select { |table| (connection.columns(table).map(&:name) & %w[made_it_own based_on_tutorial tutorial_based tutorial_url]).any? }
    assert_equal %w[projects ships], holders.sort
    assert_equal %w[made_it_own tutorial_based tutorial_url], (Ship.column_names & %w[made_it_own tutorial_based tutorial_url]).sort
    assert_equal %w[based_on_tutorial tutorial_url], (Project.column_names & %w[based_on_tutorial tutorial_url]).sort
    holders.each { |table| assert user_foreign_keys(table).any? { |fk| fk.on_delete == :cascade }, "#{table} must cascade from users" }

    user = user_with_rows_in_every_table
    assert Ship.where(user_id: user.id).where.not(made_it_own: nil).exists?, "the guard's ship must carry the explanation"
    subject = Privacy::TokenVerifier::Subject.new(emails: [], slack_id: nil, identity_id: user.hca_uid)
    Privacy::Deleter.new(subject).call(dry_run: false)
    assert_not Ship.where(user_id: user.id).exists?
    assert_not Project.where(user_id: user.id).exists?
    assert_not Ship.where.not(made_it_own: nil).where(made_it_own: "guard words about what was changed").exists?
  end

  test "the R2 deletion outbox holds no person: no key to users or anything else, no personal-looking column, only a random object key and counters" do
    assert_empty connection.foreign_keys("r2_deletions")
    assert_equal %w[attempts deleted_at enqueued_at id last_attempt_at last_error_code object_key], connection.columns("r2_deletions").map(&:name).sort
    assert_empty connection.columns("r2_deletions").map(&:name).grep(PERSONAL_COLUMN)

    user = user_with_rows_in_every_table
    assert R2Deletion.exists?, "user_with_rows_in_every_table has an outbox row"
    subject = Privacy::TokenVerifier::Subject.new(emails: [], slack_id: nil, identity_id: user.hca_uid)
    before = R2Deletion.pluck(:object_key).sort
    their_objects = ShipImage.where(user_id: user.id).pluck(:storage_key).compact + SlackProfile.where(user_id: user.id).pluck(:picture_storage_key).compact

    deleted = Privacy::Deleter.new(subject).call(dry_run: false).deleted

    assert_not deleted.key?("r2_deletions"), "the outbox is not about the person, so a deletion neither counts nor removes its rows"
    assert_equal (before + their_objects).sort, R2Deletion.pluck(:object_key).sort, "it keeps what it had, plus the random keys of the person's pictures"
    assert_not_includes R2Deletion.column_names, "user_id"
    assert(R2Deletion.pluck(:object_key).all? { |key| key.match?(ImageStore::Keys::FORMAT) })
  end

  test "every column that holds an R2 object key belongs to an ImageStore slot, and every slot a person owns cascades from users and is queued by the deletion" do
    key_columns = app_tables.flat_map { |table| connection.columns(table).map(&:name).grep(/storage_key\z/).map { |column| [ table, column ] } }
    assert_equal ImageStore::Slots.all.map { |slot| [ slot.table, slot.key ] }.sort, key_columns.sort,
                 "a new column that holds an object key must be a slot in ImageStore::Slots (and, if it belongs to a person, have an owner so Privacy::Deleter queues its objects)"

    ImageStore::Slots.owned.each do |slot|
      cascades = connection.foreign_keys(slot.table).any? { |fk| fk.to_table == "users" && fk.column == slot.owner && fk.on_delete == :cascade }
      assert cascades, "#{slot.table}.#{slot.owner} must cascade from users, or the rows (and their objects) would outlive the person"
    end
    unowned = ImageStore::Slots.all.reject(&:owner)
    unowned.each { |slot| assert_empty connection.foreign_keys(slot.table).select { |fk| fk.to_table == "users" && fk.on_delete == :cascade }, "#{slot.table} cascades from users: give its slot an owner" }
  end

  test "a person's objects in R2 are queued in the outbox with the deletion, and a dry run and an export queue nothing but report the same count" do
    user = user_with_rows_in_every_table
    keys = [ ShipImage.where(user_id: user.id).pluck(:storage_key), SlackProfile.where(user_id: user.id).pluck(:picture_storage_key) ].flatten.compact
    assert_equal 2, keys.size, "user_with_rows_in_every_table has R2-backed rows"
    subject = Privacy::TokenVerifier::Subject.new(emails: [], slack_id: nil, identity_id: user.hca_uid)
    pending_before = R2Deletion.pending.pluck(:object_key).sort

    dry = Privacy::Deleter.new(subject).call(dry_run: true)

    assert_equal 2, dry.stored_objects
    assert_equal pending_before, R2Deletion.pending.pluck(:object_key).sort, "a dry run (and so an export) writes nothing to the outbox"

    real = Privacy::Deleter.new(subject).call(dry_run: false)

    assert_equal dry, real
    assert_equal (pending_before + keys).sort, R2Deletion.pending.pluck(:object_key).sort
  end

  test "every table referencing users is counted when a user is deleted" do
    user = user_with_rows_in_every_table
    subject = Privacy::TokenVerifier::Subject.new(emails: [], slack_id: nil, identity_id: user.hca_uid)

    deleted = Privacy::Deleter.new(subject).call(dry_run: true).deleted

    # Tables that reference users directly, plus the ones that only reach a user through a project.
    # (A table whose only key to users is a nulling one, the staff access log, loses no rows when a person is deleted.)
    referencing = app_tables.select { |table| user_foreign_keys(table).any? { |fk| fk.on_delete == :cascade } }
    through_projects = %w[link_suggestions project_reviews] # a team with no members left is swept by Privacy::Deleter
    through_orders = %w[order_events order_option_selections] # the history and the chosen options of an order go with the order (ON DELETE CASCADE); order_addresses also has its own user_id key
    through_nps_answers = %w[nps_airtable_pushes] # the outbox row of an answer's push to Airtable (ON DELETE CASCADE from nps_responses); it holds no email and no text
    through_ships = %w[unified_airtable_pushes] # the outbox row of an approved ship's push to the Unified YSWS DB (ON DELETE CASCADE from ships); it holds no email, URL or text
    swept = %w[teams]
    by_address = %w[ysws_participants] # Terra's list: no key to users, Privacy::Deleter removes the rows whose address matches the subject
    through_subject = %w[admin_audit_events] # no foreign key: Privacy::Deleter removes the audit rows whose subject is the person
    assert_equal (referencing + through_projects + through_orders + through_nps_answers + through_ships + swept + by_address + through_subject + [ "users" ]).sort, deleted.keys.sort,
                 "add a row for the new table to this test so its count is proven (every table that references users must show up)"
  end
end
