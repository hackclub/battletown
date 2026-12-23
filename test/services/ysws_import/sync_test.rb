require "test_helper"
require_relative "../../support/ysws_import_helper"

# YswsImport::Sync copies a program's ships into YswsShip; sign-in matching reads only that table.
class YswsImportSyncTest < ActiveSupport::TestCase
  include YswsImportHelper
  include ActiveJob::TestHelper

  class FakeRemote
    attr_accessor :pairs, :error
    attr_reader :calls

    def initialize(pairs = [])
      @pairs, @calls = pairs, 0
    end

    def all_ships(program: nil)
      @calls += 1
      raise @error if @error

      @pairs
    end

    def screenshot_bytes(ship, timeout: nil) = nil
  end

  setup do
    YswsImport::Source::Airtable.reset_breaker!
    YswsImport::Sync.reset_kick!
    @new = users(:new_user)
    @old = users(:onboarded)
  end

  teardown do
    YswsImport::Source::Airtable.reset_breaker!
    YswsImport::Sync.reset_kick!
  end

  test "a sync upserts by record id: new rows are added, changed ones updated, none duplicated" do
    remote = FakeRemote.new([ [ "a@example.com", crescent_ship("rec1", title: "One") ], [ "b@example.com", crescent_ship("rec2") ] ])
    result = YswsImport::Sync.call(source: remote)
    assert_equal [ 2, 2 ], [ result.fetched, result.created ]
    remote.pairs = [ [ "a@example.com", crescent_ship("rec1", title: "One, renamed") ], [ "c@example.com", crescent_ship("rec3") ] ]
    result = YswsImport::Sync.call(source: remote)
    assert_equal [ 2, 1 ], [ result.fetched, result.created ]
    assert_equal 3, YswsShip.count
    assert_equal "One, renamed", YswsShip.find_by!(record_id: "rec1").title
    assert_equal 1, YswsShip.where(record_id: "rec2").count # never deleted
  end

  test "each program is synced on its own: its own rows, its own run record" do
    terra_remote = FakeRemote.new([ [ "t@example.com", terra_ship("recT1", title: "Terra One") ] ])
    crescent_remote = FakeRemote.new([ [ "c@example.com", crescent_ship("rec1") ] ])
    YswsImport::Sync.run(source: terra_remote, program: terra)
    YswsImport::Sync.run(source: crescent_remote)
    assert_equal [ [ "terra", "recT1" ], [ "crescent", "rec1" ] ].sort, YswsShip.pluck(:ysws, :record_id).sort
    assert_equal [ "crescent:sync", "terra:sync" ], JobRun.where(status: "ok").pluck(:name).sort
    assert_not_nil YswsImport::Sync.last_run(terra)[:last_ok_at]
    assert_not YswsImport::Sync.stale?(terra)
    # matching reads each program's own rows
    local = YswsImport::Source::Local.new
    assert_equal [ "Terra One" ], local.ships_for("t@example.com", program: terra).map(&:title)
    assert_equal [], local.ships_for("t@example.com", program: crescent)
  end

  test "the job syncs the program it is given, or every program" do
    calls = []
    remote = Object.new
    remote.define_singleton_method(:all_ships) { |program: nil| calls << program.key; [] }
    remote.define_singleton_method(:screenshot_bytes) { |*, **| nil }
    YswsImport.instance_variable_set(:@remote, remote)
    YswsSyncJob.perform_now("terra")
    assert_equal [ "terra" ], calls
    calls.clear
    YswsSyncJob.perform_now
    assert_equal %w[crescent terra], calls
  ensure
    YswsImport.reset!
  end

  test "a Terra screenshot reaches the importer from the local table" do
    png = YswsImport::Fake.picture(10, 20, 30)
    webp = Tempfile.create([ "x", ".png" ], binmode: true) { |f| f.write(png); f.flush; ShipImages::Processor.call(f.path).content }
    YswsShip.create!(ysws: "terra", record_id: "recT1", email: "new@example.com", title: "Shot", screenshot: webp, synced_at: Time.current)
    YswsImport::Matcher.call(@new, source: YswsImport::Source::Local.new)
    assert @new.imported_ships.for_program("terra").sole.screenshot?
  end

  test "kick_if_stale queues only the programs that are stale" do
    JobRun.create!(name: "crescent:sync", started_at: 1.minute.ago, finished_at: 1.minute.ago, status: "ok")
    assert_enqueued_with(job: YswsSyncJob, args: [ "terra" ]) { assert YswsImport::Sync.kick_if_stale(enabled: true) }
    assert_no_enqueued_jobs(only: YswsSyncJob) { YswsImport::Sync.reset_kick!; JobRun.create!(name: "terra:sync", started_at: 1.minute.ago, finished_at: 1.minute.ago, status: "ok"); YswsImport::Sync.kick_if_stale(enabled: true) }
  end

  test "a failed sync keeps the old rows, records the failure, and the next success records ok" do
    remote = FakeRemote.new([ [ "a@example.com", crescent_ship("rec1") ] ])
    YswsImport::Sync.run(source: remote)
    remote.error = YswsImport::Source::Airtable::Unavailable.new("Airtable::Error::Timeout")
    assert_raises(YswsImport::Source::Airtable::Unavailable) { YswsImport::Sync.run(source: remote) }
    assert_equal 1, YswsShip.count
    last = YswsImport::Sync.last_run
    assert_not last[:ok]
    assert_equal "YswsImport::Source::Airtable::Unavailable", last[:error]
    assert_equal "Airtable::Error::Timeout", last[:reason]
    assert_not_nil last[:last_ok_at]
    remote.error = nil
    YswsImport::Sync.run(source: remote)
    assert YswsImport::Sync.last_run[:ok]
  end

  test "a failed sync records the Airtable code and status, never the token" do
    ENV["AIRTABLE_TOKEN"] = "patSECRET.token123"
    airtable = YswsImport::Source::Airtable.new(client: Struct.new(:error) { def list_program_rows(program:) = raise(error) }.new(Airtable::Error::NotFound.new))
    log = StringIO.new
    original, Rails.logger = Rails.logger, ActiveSupport::Logger.new(log)
    begin
      YswsImport.instance_variable_set(:@remote, airtable)
      YswsSyncJob.perform_now
    ensure
      YswsImport.reset!
      Rails.logger = original
    end
    last = YswsImport::Sync.last_run
    assert_equal "not_found (404)", last[:reason]
    assert_includes log.string, "not_found (404)"
    assert_no_match(/patSECRET/, log.string + last.to_s)
  ensure
    ENV.delete("AIRTABLE_TOKEN")
  end

  test "a sync fetches a screenshot once and keeps it; a failed picture is not retried for a day" do
    png = YswsImport::Fake.picture(1, 2, 3)
    remote = FakeRemote.new([ [ "a@example.com", crescent_ship("rec1", picture: true) ], [ "b@example.com", crescent_ship("rec2", picture: true) ] ])
    remote.define_singleton_method(:screenshot_bytes) { |ship, timeout: nil| ship.record_id == "rec1" ? png : nil }
    assert_equal 1, YswsImport::Sync.call(source: remote).screenshots
    assert YswsShip.find_by!(record_id: "rec1").screenshot.present?
    assert_nil YswsShip.find_by!(record_id: "rec2").screenshot
    assert_not_nil YswsShip.find_by!(record_id: "rec2").screenshot_tried_at
    assert_equal 0, YswsImport::Sync.call(source: remote).screenshots
    assert YswsShip.find_by!(record_id: "rec1").screenshot.present? # an update never wipes it
  end

  test "a sync is skipped while the breaker is open" do
    YswsImport::Source::Airtable.trip_breaker!(StandardError.new)
    remote = FakeRemote.new
    assert_equal :skipped, YswsImport::Sync.run(source: remote)
    assert_equal 0, remote.calls
  end

  test "the job never raises, even when the sync does" do
    YswsImport.instance_variable_set(:@remote, FakeRemote.new.tap { |r| r.error = RuntimeError.new("boom") })
    assert_nothing_raised { YswsSyncJob.perform_now }
  ensure
    YswsImport.reset!
  end

  test "matching reads the local table by email, ignoring case and whitespace" do
    YswsShip.create!(ysws: "crescent", record_id: "rec1", email: "new@example.com", title: "Pixel Garden", synced_at: Time.current)
    @new.update_columns(email: "  New@Example.COM ")
    assert YswsImport::Matcher.call(@new.reload, source: YswsImport::Source::Local.new)
    assert_equal 1, @new.projects.count
    assert_equal [], YswsImport::Source::Local.new.ships_for("   ")
    assert_equal 1, YswsImport::Source::Local.new.ships_for(" NEW@example.com\n").size
  end

  test "a local screenshot reaches the importer as bytes" do
    png = YswsImport::Fake.picture(10, 20, 30)
    webp = Tempfile.create([ "x", ".png" ], binmode: true) { |f| f.write(png); f.flush; ShipImages::Processor.call(f.path).content }
    YswsShip.create!(ysws: "crescent", record_id: "rec1", email: "new@example.com", title: "Shot", screenshot: webp, synced_at: Time.current)
    local = YswsImport::Source::Local.new
    ship = local.ships_for("new@example.com").sole
    assert ship.screenshot_url.start_with?("local:")
    YswsImport::Matcher.call(@new, source: local)
    assert @new.imported_ships.sole.screenshot?
  end

  test "an existing player is stamped from the local table, and a table with no match is still an answer" do
    assert_not YswsImport::Matcher.call(@old, source: YswsImport::Source::Local.new)
    assert_not_nil @old.reload.ysws_import_checked_at
  end

  test "kick_if_stale queues one sync when the copy is empty or old, and not again soon" do
    assert_not YswsImport::Sync.kick_if_stale(enabled: false)
    assert_enqueued_with(job: YswsSyncJob, args: [ "crescent" ]) { assert YswsImport::Sync.kick_if_stale(enabled: true) }
    assert_not YswsImport::Sync.kick_if_stale(enabled: true)
    YswsImport::Sync.reset_kick!
    YswsImport::Program.all.each { |program| JobRun.create!(name: program.sync_job, started_at: 1.minute.ago, finished_at: 1.minute.ago, status: "ok") }
    assert_not YswsImport::Sync.kick_if_stale(enabled: true) # fresh copies
  end
end
