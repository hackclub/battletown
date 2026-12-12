require "test_helper"
require_relative "../../support/fake_airtable"

# The Loops user sync (Loops::UserSync), against a loopback stand-in for the Loops users table (never the real Airtable): what a row carries, who is
# sent and who never is, that a run is an upsert and never makes a second row for a person, that a change in flight is not lost, and every way it can stop.
class Loops::UserSyncTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 12, 11, 15, 0, 0)
  # Made-up, well-formed ids: the real ones are blank in config/airtable.yml until the owner has made the columns.
  F = Airtable::LoopsConfig::LOGICAL_FIELDS.each_with_index.to_h { |name, index| [ name, "fld#{format('%014d', index + 1)}" ] }.freeze

  setup do
    Flipper.enable(:loops_sync)
    base = Airtable::LoopsConfig.from_hash(Rails.application.config_for(:airtable).fetch(:loops_users))
    config = base.with(base_id: "appTESTLOOPSUSERS", table_id: "tblTESTLOOPSUSERS", fields: F)
    @fake = FakeAirtable.new(config)
    @config = config.with(base_url: @fake.url, min_interval: 0.0, open_timeout: 1, read_timeout: 1)
    @pacer = Airtable::Pacer.new(0.0)
    @was_env = ENV["AIRTABLE_TOKEN"]
    ENV["AIRTABLE_TOKEN"] = FakeAirtable::TOKEN
    User.update_all(loops_synced_at: NOW) # the fixtures' players are not what these tests are about
    @window = 0
  end

  teardown do
    violations = @fake.violations
    @fake.stop
    ENV["AIRTABLE_TOKEN"] = @was_env
    assert_empty violations.map { |request| "#{request.verb} #{request.path}" }, "the sync may only PATCH the Loops users table's records path"
  end

  def player(email: "pat#{SecureRandom.hex(3)}@example.com", name: "Pat Example", **attrs)
    User.create!({ hca_uid: "ident!loops#{SecureRandom.hex(4)}", email: email, display_name: name }.merge(attrs))
  end

  def sync(**options)
    options[:client] ||= Airtable::Client.new(config: @config, pacer: @pacer)
    Loops::UserSync.run(config: @config, now: NOW, **options)
  end

  # A ship straight into the table (these tests are about the sync, not about shipping).
  def ship(user, project, status: "submitted", at: NOW - 2.hours)
    @window += 1
    day = Date.new(2026, 10, 1) + @window
    Ship.create!(user: user, project: project, status: status, description: "Built it.", repo_url: "https://github.com/octo/space-farm", demo_url: "https://example.com/play",
                 coded_seconds: 3600, window_start_date: day, window_end_date: day, daily_seconds: { day.iso8601 => 3600 }, hackatime_projects: [ "space-farm" ],
                 submitted_at: (at unless status == "draft"), tutorial_based: false,
                 **(status == "approved" ? { approved_seconds: 3000, reviewed_at: at + 1.hour, reviewer: users(:onboarded) } : {}))
  end

  def row_of(email) = @fake.rows.find { |row| row[:fields][F[:email]] == email }&.fetch(:fields)

  # --- what a row carries ---

  test "a player's row carries their email, name, current project, last ship and last sign-in, and they are marked sent" do
    user = player(email: "Pat.Example@Example.com", name: "pat_the_coder", first_name: "Pat", last_name: "Example")
    project = Project.create!(user: user, name: "Space Farm", kind: "game")
    ship(user, project, status: "approved", at: Time.utc(2026, 12, 11, 9, 30))
    user.update_columns(last_signed_in_at: Time.utc(2026, 12, 11, 14, 5), loops_synced_at: nil)

    result = sync

    assert_equal [ 1, 1, 0 ], [ result[:sent], result[:requests], result[:halted] ]
    assert_equal({ F[:email] => "pat.example@example.com", F[:first_name] => "Pat", F[:last_name] => "Example", F[:current_project] => "Space Farm",
                   F[:last_shipped_at] => "2026-12-11T09:30:00Z", F[:last_signed_in_at] => "2026-12-11T14:05:00Z",
                   F[:unshipped_project] => nil, F[:unshipped_hours] => nil, F[:started_coding_at] => nil }, @fake.rows.sole[:fields])
    assert_equal NOW, user.reload.loops_synced_at
    assert_equal [ "PATCH" ], @fake.requests.map(&:verb)
    assert_equal false, @fake.requests.sole.json["typecast"]
    assert_equal [ F[:email] ], @fake.requests.sole.json.dig("performUpsert", "fieldsToMergeOn")
  end

  test "the name goes in two plain columns, first and last from Hack Club Auth, and a player with none stored is sent blank, never their display name" do
    player(email: "both@example.com", name: "pat_the_coder", first_name: "Pat", last_name: "Example")
    player(email: "first@example.com", name: "Display Only", first_name: "Solo", last_name: nil)
    player(email: "last@example.com", name: "Display Only", first_name: nil, last_name: "Surname")
    player(email: "none@example.com", name: "battle blob", first_name: nil, last_name: " ")
    player(email: "nothing@example.com", name: nil)

    sync

    parts = %w[both first last none nothing].map { |who| row_of("#{who}@example.com").values_at(F[:first_name], F[:last_name]) }
    assert_equal [ %w[Pat Example], [ "Solo", nil ], [ nil, "Surname" ], [ nil, nil ], [ nil, nil ] ], parts
  end

  test "the current project is the active one, blank when there is none" do
    user = player(email: "active@example.com")
    Project.create!(user: user, name: "First", kind: "game")
    second = Project.create!(user: user, name: "Second", kind: "game")
    second.make_active!
    none = player(email: "none@example.com")

    sync

    assert_equal "Second", row_of("active@example.com")[F[:current_project]]
    assert_nil row_of("none@example.com")[F[:current_project]]
    assert_nil row_of("none@example.com")[F[:last_shipped_at]]
    assert_nil row_of("none@example.com")[F[:last_signed_in_at]]
    assert none.persisted?
  end

  test "the last ship is the newest one sent in: a draft and a withdrawn ship do not count, a rejected one does" do
    user = player(email: "shipper@example.com")
    project = Project.create!(user: user, name: "Space Farm", kind: "game")
    ship(user, project, status: "approved", at: NOW - 3.days)
    ship(user, project, status: "withdrawn", at: NOW - 1.hour)
    ship(user, project, status: "draft")
    user.update_columns(loops_synced_at: nil)

    sync

    assert_equal (NOW - 3.days).iso8601, row_of("shipper@example.com")[F[:last_shipped_at]]

    ship(user, project, status: "submitted", at: NOW - 2.hours)
    user.update_columns(loops_synced_at: nil)
    sync

    assert_equal (NOW - 2.hours).iso8601, row_of("shipper@example.com")[F[:last_shipped_at]]
  end

  # --- who is sent ---

  test "nobody who has no email, switched email off, or is staff or a test player is ever sent" do
    player(email: "sent@example.com")
    player(email: nil)
    player(email: "off@example.com", email_opted_out_at: NOW - 1.day)
    player(email: "staff@example.com", analytics_excluded: true)
    User.where(email: "staff@example.com").update_all(analytics_excluded: true) # the model refreshes the flag on every save

    result = sync

    assert_equal [ "sent@example.com" ], @fake.rows.map { |row| row[:fields][F[:email]] }
    assert_equal 1, result[:sent]
  end

  test "a player already sent is not sent again until the refresh is due, then they are, and never as a second row" do
    user = player(email: "again@example.com")

    assert_equal 1, sync[:sent]
    assert_equal 0, sync[:sent], "nothing is due"
    assert_equal 1, @fake.requests.size

    user.update_columns(loops_synced_at: NOW - 25.hours)
    assert_equal 1, sync[:sent]
    user.update_columns(loops_synced_at: NOW - 23.hours)
    assert_equal 0, sync[:sent]
    assert_equal 1, @fake.rows.size, "an upsert on Email, so still one row"
  end

  test "a change makes the player due: a sign-in, a ship sent in, the active project or its name, the name, the email, switching email off" do
    user = player(email: "changes@example.com")
    project = Project.create!(user: user, name: "Space Farm", kind: "game")
    sync
    flagged = -> { user.reload.loops_synced_at.nil? }

    assert_not flagged.call
    user.record_sign_in!(NOW)
    assert flagged.call, "sign-in"
    assert_equal NOW, user.reload.last_signed_in_at

    [ [ "a ship sent in", -> { ship(user, project) } ], [ "the project's name", -> { project.update!(name: "Space Farm 2") } ],
      [ "a new active project", -> { Project.create!(user: user, name: "Other", kind: "game").make_active! } ],
      [ "the name", -> { user.update!(display_name: "Pat Two") } ], [ "the first name", -> { user.update!(first_name: "Patricia") } ],
      [ "the last name", -> { user.update!(last_name: "Sample") } ], [ "the email", -> { user.update!(email: "changed@example.com") } ],
      [ "switching email off", -> { user.update!(email_opted_out_at: NOW) } ],
      [ "a ship withdrawn", -> { ship(user, project).update!(status: "withdrawn") } ],
      [ "the active project taking its name from Hackatime", -> { Project.create!(user: user, name: "", kind: "game").tap { |nameless| nameless.make_active! }.adopt_name_from("space-farm") } ] ].each do |what, change|
      user.update_columns(loops_synced_at: NOW)
      change.call
      assert flagged.call, "#{what} makes the player due"
    end

    user.update_columns(loops_synced_at: NOW)
    user.update!(prize_key: nil, pace_minutes: 30) # something Loops never shows
    assert_not flagged.call, "an unrelated change does not"
    draft = ship(user, project, status: "draft")
    assert_not flagged.call, "a draft is not a ship sent in (#{draft.status})"
  end

  test "deleting the active project when no other takes its place makes the player due, so Loops does not keep the old name" do
    user = player(email: "deleter@example.com")
    project = Project.create!(user: user, name: "Gone Soon", kind: "game")
    sync
    assert_equal "Gone Soon", row_of("deleter@example.com")[F[:current_project]]

    project.discard!
    assert_nil user.reload.loops_synced_at
    sync

    assert_nil row_of("deleter@example.com")[F[:current_project]]
  end

  # --- batching, order, duplicates ---

  test "twelve players go in two requests of ten and two, the longest waiting first, and a second run has nothing to do" do
    users = Array.new(12) { |index| player(email: "p#{index}@example.com") }
    users.last.update_columns(loops_synced_at: NOW - 3.days) # sent before, long ago: still after those never sent

    result = sync

    assert_equal [ 12, 2 ], [ result[:sent], result[:requests] ]
    assert_equal [ 10, 2 ], @fake.requests.map { |request| request.records.size }
    assert_equal "p11@example.com", @fake.requests.last.records.last["fields"][F[:email]]
    assert_equal 12, @fake.rows.size
    assert_equal [ 0, 0 ], sync.values_at(:sent, :requests)
  end

  test "a run sends at most run_cap players, and the rest wait for the next" do
    Array.new(5) { |index| player(email: "cap#{index}@example.com") }
    @config = @config.with(run_cap: 3, batch_size: 2)

    first = sync
    second = sync

    assert_equal [ 3, 2 ], [ first[:sent], second[:sent] ]
    assert_equal 5, @fake.rows.size
  end

  test "two players with one email make one row, from whoever signed in last, and both count as sent" do
    older = player(email: "shared@example.com", first_name: "Older")
    newer = player(email: "Shared@example.com", first_name: "Newer")
    older.update_columns(last_signed_in_at: NOW - 3.days)
    newer.update_columns(last_signed_in_at: NOW - 1.day)

    result = sync

    assert_equal [ 2, 1 ], [ result[:sent] + result[:duplicates], @fake.rows.size ]
    assert_equal "Newer", @fake.rows.sole[:fields][F[:first_name]]
    assert_equal [ NOW, NOW ], [ older.reload.loops_synced_at, newer.reload.loops_synced_at ]
  end

  # --- when it does nothing, or stops ---

  test "with the flag off nothing is sent and nobody is marked" do
    user = player
    without_feature(:loops_sync) { assert_equal Loops::UserSync::TALLIES.index_with(0), sync }

    assert_empty @fake.requests
    assert_nil user.reload.loops_synced_at
  end

  test "with the table's field ids blank the run counts a halt and sends nothing" do
    user = player
    result = Loops::UserSync.run(config: @config.with(fields: {}), now: NOW)

    assert_equal [ 1, 1 ], result.values_at(:halted, :not_configured)
    assert_empty @fake.requests
    assert_nil user.reload.loops_synced_at
  end

  test "with no token the run counts a halt, and nobody is marked" do
    user = player
    ENV["AIRTABLE_TOKEN"] = nil

    result = Loops::UserSync.run(config: @config, now: NOW)

    assert_equal 1, result[:halted]
    assert_empty @fake.requests
    assert_nil user.reload.loops_synced_at
  end

  {
    "a refused token" => [ [ 401, { "error" => { "type" => "AUTHENTICATION_REQUIRED" } } ], "unauthorized" ],
    "a rate limit" => [ [ 429, { "error" => "RATE_LIMIT_REACHED" }, { "Retry-After" => "7" } ], "rate_limited" ],
    "Airtable down" => [ [ 503, { "error" => "SERVER" } ], "server_error" ],
    "a missing table" => [ [ 404, { "error" => "NOT_FOUND" } ], "not_found" ],
    "a changed table" => [ [ 422, { "error" => { "type" => "UNKNOWN_FIELD_NAME" } } ], "unknown_field" ]
  }.each do |what, (answer, code)|
    test "#{what} ends the run at once, gives the claim back, and the next run sends them" do
      users = Array.new(3) { |index| player(email: "stop#{index}@example.com") }
      @config = @config.with(batch_size: 2)
      @fake.on_patch { |_request, _fake| answer }
      log = capture_warnings { @result = sync }

      assert_equal [ 0, 1, 1 ], @result.values_at(:sent, :requests, :halted)
      assert_equal [ nil, nil, nil ], users.map { |user| user.reload.loops_synced_at }, "everyone is still due"
      assert_includes log, "loops.sync halted (#{code})"

      later = sync

      assert_equal 3, later[:sent]
      assert_equal 3, @fake.rows.size
    end
  end

  test "a dropped connection ends the run and gives the claim back" do
    user = player
    @fake.on_patch { |_request, _fake| :drop }

    result = sync

    assert_equal [ 0, 1 ], result.values_at(:sent, :halted)
    assert_nil user.reload.loops_synced_at
  end

  # --- one bad row never blocks the rest ---

  test "a batch Airtable refuses for a value is sent one player at a time, and only the bad one is left" do
    good = [ player(email: "good1@example.com"), player(email: "good2@example.com") ]
    bad = player(email: "bad@example.com")
    @fake.refuse_if = ->(fields) { fields[F[:email]] == "bad@example.com" }
    log = capture_warnings { @result = sync }

    assert_equal [ 2, 1, 0 ], @result.values_at(:sent, :failed, :halted)
    assert_equal 4, @result[:requests], "one for the batch, then one per player"
    assert_equal %w[good1@example.com good2@example.com], @fake.rows.map { |row| row[:fields][F[:email]] }.sort
    assert_equal [ NOW, NOW ], good.map { |user| user.reload.loops_synced_at }
    assert_equal NOW, bad.reload.loops_synced_at, "the bad one waits for the refresh instead of being asked again every run"
    assert_includes log, "loops.sync refused (invalid_value)"
  end

  test "a player alone in a request who is refused is failed, and the run goes on" do
    player(email: "bad@example.com")
    player(email: "fine@example.com")
    @config = @config.with(batch_size: 1)
    @fake.refuse_if = ->(fields) { fields[F[:email]] == "bad@example.com" }

    result = sync

    assert_equal [ 1, 1, 0 ], result.values_at(:sent, :failed, :halted)
  end

  # --- a change while the request is in flight ---

  test "a change that lands while the request is on its way is sent in the same run instead of being lost" do
    user = player(email: "busy@example.com")
    project = Project.create!(user: user, name: "Before", kind: "game")
    @fake.on_patch do |request, fake|
      project.update!(name: "After") # the player renames it while the first request is still out
      fake.send(:upsert, request)
    end

    result = sync

    assert_equal [ 2, 2 ], result.values_at(:sent, :requests)
    assert_equal "After", @fake.rows.sole[:fields][F[:current_project]]
    assert_equal NOW, user.reload.loops_synced_at
  end

  # --- coded and not shipped ---

  # Coded time on a project linked to a Hackatime project (the ledger the ship page reads). The player signed up well before the date, so it counts.
  def coded_project(user, name, hours, hackatime: name.parameterize, on: Date.new(2026, 12, 1), recorded: Time.utc(2026, 12, 2))
    user.update_columns(created_at: Time.utc(2026, 9, 14), signed_up_on: Date.new(2026, 9, 14)) unless user.signed_up_on == Date.new(2026, 9, 14)
    project = Project.create!(user: user, name: name, kind: "game")
    project.hackatime_links.create!(user_id: user.id, hackatime_project: hackatime, link_method: "manual")
    HourEntry.create!(user: user, local_date: on, seconds: (hours * 3600).to_i, source: "manual", note: "test", hackatime_project: hackatime,
                      idempotency_key: SecureRandom.hex(8), recorded_at: recorded)
    project
  end

  test "someone who has coded on a linked project and not shipped is sent that project and its hours" do
    user = player(email: "coder@example.com")
    coded_project(user, "Small One", 1)
    coded_project(user, "Big One", 3.26)

    sync

    fields = row_of("coder@example.com")
    assert_equal [ "Big One", 3.3 ], [ fields[F[:unshipped_project]], fields[F[:unshipped_hours]] ]
  end

  test "nothing is sent for the unshipped fields as a value when there is no coded time, and a project with no link has none" do
    user = player(email: "idle@example.com")
    Project.create!(user: user, name: "Unlinked", kind: "game")

    sync

    fields = row_of("idle@example.com")
    assert_nil fields[F[:unshipped_project]]
    assert_nil fields[F[:unshipped_hours]]
  end

  test "once it is shipped the unshipped fields go blank, and time coded after the ship shows again" do
    user = player(email: "shipper2@example.com")
    project = coded_project(user, "Space Farm", 2, hackatime: "space-farm")
    sync
    assert_equal 2.0, row_of("shipper2@example.com")[F[:unshipped_hours]]

    ship = ship(user, project, status: "submitted", at: Time.utc(2026, 12, 5, 12))
    ship.update_columns(hackatime_projects: [ "space-farm" ], window_start_date: Date.new(2026, 12, 1), window_end_date: Date.new(2026, 12, 1))
    user.update_columns(loops_synced_at: nil)
    sync
    assert_nil row_of("shipper2@example.com")[F[:unshipped_project]], "the ship covers it"
    assert_nil row_of("shipper2@example.com")[F[:unshipped_hours]]

    HourEntry.create!(user: user, local_date: Date.new(2026, 12, 8), seconds: 5400, source: "manual", note: "test", hackatime_project: "space-farm",
                      idempotency_key: SecureRandom.hex(8), recorded_at: Time.utc(2026, 12, 8, 20))
    user.update_columns(loops_synced_at: nil)
    sync
    assert_equal [ "Space Farm", 1.5 ], row_of("shipper2@example.com").values_at(F[:unshipped_project], F[:unshipped_hours])
  end

  test "an archived project's time is not offered" do
    user = player(email: "archive@example.com")
    coded_project(user, "Old Thing", 4).archive!

    sync

    assert_nil row_of("archive@example.com")[F[:unshipped_project]]
  end

  test "if the unshipped time cannot be worked out for someone, those two fields are left out of their row and everyone else still goes" do
    broken = player(email: "broken@example.com")
    fine = player(email: "fine2@example.com")
    coded_project(broken, "Broken", 2)
    coded_project(fine, "Fine", 2)
    real = Ships::Window.method(:call)
    failing = lambda do |project, **options|
      raise "boom" if project.name == "Broken"

      real.call(project, **options)
    end
    log = capture_warnings { stub_method(Ships::Window, :call, failing) { @result = sync } }

    assert_equal [ 2, 0 ], @result.values_at(:sent, :halted)
    assert_equal [ "Fine", 2.0 ], row_of("fine2@example.com").values_at(F[:unshipped_project], F[:unshipped_hours])
    assert_not_includes log, "boom"
  end

  test "linking or unlinking a Hackatime project makes the player due" do
    user = player(email: "linker@example.com")
    project = Project.create!(user: user, name: "Linkable", kind: "game")
    sync

    link = project.hackatime_links.create!(user_id: user.id, hackatime_project: "linkable", link_method: "manual")
    assert_nil user.reload.loops_synced_at, "linking"

    sync
    link.destroy!
    assert_nil user.reload.loops_synced_at, "unlinking"
  end

  # --- started coding ---

  def hackatime_time(user, name, at:, seconds: 3600, on: Date.new(2026, 12, 1), source: "hackatime", **more)
    HourEntry.create!(user: user, local_date: on, seconds: seconds, source: source, note: (source == "hackatime" ? nil : "test"), hackatime_project: name,
                      idempotency_key: SecureRandom.hex(8), recorded_at: at, **more)
  end

  test "started coding is the first time Hackatime time arrived on a project they linked, and blank for someone who never has" do
    coder = player(email: "started@example.com")
    never = player(email: "never@example.com")
    project = Project.create!(user: coder, name: "Farm", kind: "game")
    project.hackatime_links.create!(user_id: coder.id, hackatime_project: "farm", link_method: "manual")
    hackatime_time(coder, "farm", at: Time.utc(2026, 12, 4, 10))
    hackatime_time(coder, "farm", at: Time.utc(2026, 12, 2, 9, 30), on: Date.new(2026, 12, 2)) # recorded earlier, so this is the first
    Project.create!(user: never, name: "Empty", kind: "game").hackatime_links.create!(user_id: never.id, hackatime_project: "empty", link_method: "manual")

    sync

    assert_equal "2026-12-02T09:30:00Z", row_of("started@example.com")[F[:started_coding_at]]
    assert_nil row_of("never@example.com")[F[:started_coding_at]]
  end

  test "time on a Hackatime project that is not linked, manual or adjustment time, a negative row, and a staff member's simulated time do not count as coding" do
    user = player(email: "doesnotcount@example.com")
    project = Project.create!(user: user, name: "Linked", kind: "game")
    project.hackatime_links.create!(user_id: user.id, hackatime_project: "linked", link_method: "manual")
    hackatime_time(user, "somewhere-else", at: Time.utc(2026, 12, 3)) # Hackatime time, but not on a linked project
    hackatime_time(user, "linked", at: Time.utc(2026, 12, 3), source: "manual") # a manual credit is not Hackatime time
    hackatime_time(user, "linked", at: Time.utc(2026, 12, 3), source: "adjustment", seconds: -600)
    hackatime_time(user, "linked", at: Time.utc(2026, 12, 3), source: "adjustment", seconds: 600, created_by: "staff:simulation:#{user.id}")

    sync

    assert_nil row_of("doesnotcount@example.com")[F[:started_coding_at]]
  end

  test "if when they started coding cannot be read, the field is left out of the batch's rows instead of saying never" do
    user = player(email: "unread@example.com")
    log = capture_warnings do
      stub_method(HourEntry, :where, ->(*) { raise "ledger down" }) { sync }
    end

    assert_not_includes row_of("unread@example.com").keys, F[:started_coding_at]
    assert_equal "unread@example.com", row_of("unread@example.com")[F[:email]]
    assert_includes log, "loops.sync started coding failed"
    assert user.reload.loops_synced_at
  end

  test "the first Hackatime time a player gets makes them due, and later time does not" do
    user = player(email: "firsttime@example.com")
    sync
    assert_equal NOW, user.reload.loops_synced_at

    hackatime_time(user, "farm", at: Time.utc(2026, 12, 2))
    assert_nil user.reload.loops_synced_at, "the first row"

    user.update_columns(loops_synced_at: NOW)
    hackatime_time(user, "farm", at: Time.utc(2026, 12, 3), on: Date.new(2026, 12, 3))
    assert_equal NOW, user.reload.loops_synced_at, "a later row changes nothing"

    other = player(email: "manualonly@example.com")
    other.update_columns(loops_synced_at: NOW)
    hackatime_time(other, nil, at: Time.utc(2026, 12, 2), source: "manual")
    assert_equal NOW, other.reload.loops_synced_at, "a manual credit is not Hackatime time"
  end

  # --- the review's findings ---

  test "a change that lands right after the players are read is not lost: they stay due and the next pass sends it" do
    user = player(email: "late@example.com")
    fired = false
    # The moment the claim's read of the players has run (the only query that orders users by id), the player signs in.
    watcher = lambda do |*, payload|
      next if fired || !payload[:sql].include?('FROM "users" WHERE "users"."id"') || !payload[:sql].include?('ORDER BY "users"."id" ASC')

      fired = true
      user.record_sign_in!(Time.utc(2026, 12, 11, 14, 59))
    end

    result = ActiveSupport::Notifications.subscribed(watcher, "sql.active_record") { sync }

    assert fired, "the watcher saw the claim's read"
    assert_equal "2026-12-11T14:59:00Z", @fake.rows.sole[:fields][F[:last_signed_in_at]], "the sign-in reached Airtable in the same run"
    assert_equal 2, result[:requests], "sent once with the old time, then again because the sign-in made them due"
    assert_equal NOW, user.reload.loops_synced_at
  end

  test "players who share an email are one row from whoever signed in last, even when only one of them is due and when the batches are one player wide" do
    older = player(email: "twin@example.com", first_name: "Older Twin")
    newer = player(email: "TWIN@example.com", first_name: "Newer Twin")
    older.update_columns(last_signed_in_at: NOW - 3.days, loops_synced_at: nil)
    newer.update_columns(last_signed_in_at: NOW - 1.day, loops_synced_at: NOW - 1.hour) # not due: only the older one is
    @config = @config.with(batch_size: 1)

    result = sync

    assert_equal [ 1, 1 ], [ result[:requests], @fake.rows.size ]
    assert_equal "Newer Twin", @fake.rows.sole[:fields][F[:first_name]]
    assert_equal [ NOW, NOW ], [ older.reload.loops_synced_at, newer.reload.loops_synced_at ]
  end

  test "refusals in a row stop the run and turn it red instead of failing every player quietly, and give back the claim of the ones not tried" do
    users = Array.new(12) { |index| player(email: "refused#{index}@example.com") }
    @fake.refuse_if = ->(_fields) { true } # a column of the wrong type: every request is refused
    log = capture_warnings { @result = sync }

    assert_equal [ 1, Loops::UserSync::REFUSAL_STREAK ], @result.values_at(:halted, :requests)
    assert_equal 4, @result[:failed]
    claimed = users.count { |user| user.reload.loops_synced_at == NOW }
    assert_equal 3, claimed, "the three refused before the stop wait for the refresh"
    assert_equal 9, users.count { |user| user.loops_synced_at.nil? }, "the one that tripped the stop and the ones not tried are due again at once"
    assert_includes log, "loops.sync halted (invalid_value)"
  end

  test "a player who is only refused now and then is failed and the run goes on, because other requests are taken in between" do
    players = Array.new(3) { |index| player(email: "mixed#{index}@example.com") }
    @config = @config.with(batch_size: 1)
    @fake.refuse_if = ->(fields) { fields[F[:email]] == "mixed1@example.com" }

    result = sync

    assert_equal [ 2, 1, 0 ], result.values_at(:sent, :failed, :halted)
    assert_equal 3, players.count { |user| user.reload.loops_synced_at == NOW }
  end

  test "an unexpected error gives back the claim, even in the one-at-a-time retry, and is counted as a halt" do
    users = Array.new(3) { |index| player(email: "boom#{index}@example.com") }
    @fake.refuse_if = ->(fields) { fields[F[:email]] == "boom0@example.com" } # the batch is refused, so the retry loop runs
    calls = 0
    sync_class = Class.new(Loops::UserSync) do
      private

      define_method(:request) do |fields|
        calls += 1
        raise "disk on fire" if calls == 3 # the third request: inside the retry loop
        super(fields)
      end
    end

    result = sync_class.new(config: @config, client: Airtable::Client.new(config: @config, pacer: @pacer), now: NOW).run

    assert_equal 1, result[:halted]
    assert(users.all? { |user| user.reload.loops_synced_at.nil? || user.loops_synced_at == NOW })
    assert_operator users.count { |user| user.loops_synced_at.nil? }, :>=, 1, "the ones not sent are due again"
  end

  test "a staff or test player on the live lists is never sent, even before their stored flag has been refreshed" do
    listed = player(email: "listed@example.com")
    player(email: "ordinary@example.com")
    was = ENV["ANALYTICS_EXCLUDE_HCA_UIDS"]
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = listed.hca_uid

    sync

    assert_equal [ "ordinary@example.com" ], @fake.rows.map { |row| row[:fields][F[:email]] }
  ensure
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = was
  end

  # --- what is kept and logged ---

  test "no email, name or project is logged, and the token is not either" do
    user = player(email: "secret.person@example.com", name: "Secret Person")
    Project.create!(user: user, name: "Secret Project", kind: "game")
    @fake.on_patch { |_request, _fake| [ 422, { "error" => { "type" => "INVALID_VALUE_FOR_COLUMN", "message" => "secret.person@example.com Secret Person" } } ] }
    log = capture_warnings { sync }

    [ "secret.person", "Secret Person", "Secret Project", FakeAirtable::TOKEN ].each { |text| assert_not_includes log, text }
  end

  private

  def capture_warnings
    io = StringIO.new
    was = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = was
  end
end
