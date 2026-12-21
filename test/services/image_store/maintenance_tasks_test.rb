require "test_helper"
require "rake"
require_relative "../../support/r2_rows_helper"

# The r2:backfill, r2:verify, r2:restore, r2:sweep, r2:status and r2:drain_deletions tasks, run as an operator would: arguments in the environment,
# counts on stdout, an exit status. Everything against the local stand-in for R2.
class ImageStoreMaintenanceTasksTest < ActiveSupport::TestCase
  include R2RowsHelper

  TASKS = %w[r2:backfill r2:verify r2:restore r2:sweep r2:status r2:drain r2:drain_deletions].freeze
  ARGUMENTS = %w[APPLY TABLE LIMIT BATCH PAUSE_MS FULL FORCE LIMIT_PAGES].freeze

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("r2:backfill")
    TASKS.each { |name| Rake::Task[name].reenable }
    r2_fast_timeouts
    @saved = ENV.to_h.slice(*ARGUMENTS)
    ARGUMENTS.each { |name| ENV.delete(name) }
  end

  teardown do
    ARGUMENTS.each { |name| ENV.delete(name) }
    @saved.each { |name, value| ENV[name] = value }
  end

  # Runs a task with the given arguments in the environment: [stdout, exit status or nil].
  def run_task(name, **arguments)
    arguments.each { |argument, value| ENV[argument.to_s.upcase] = value.to_s }
    TASKS.each { |task| Rake::Task[task].reenable } # (r2:drain_deletions runs r2:drain first, which has to be allowed to run again too)
    status = nil
    output = capture_io do
      Rake::Task[name].invoke
    rescue SystemExit => exit
      status = exit.status
    end.first
    [ output, status ]
  end

  def assert_clean(output)
    [ R2StubHelper::SECRET, R2StubHelper::KEY_ID, R2StubHelper::BUCKET, "127.0.0.1", @r2.port.to_s, "images/" ].each { |secret| assert_not_includes output, secret }
  end

  def last_run(name) = JobRun.where(name: name).order(:id).last

  # --- r2:backfill ----------------------------------------------------------------------------------------------------------------------------

  test "r2:backfill with no arguments is a dry run over every table: counts only, no request, no change" do
    pg_row(ImageStore::Slots::SHOP, 1)
    2.times { |index| pg_row(ImageStore::Slots::BOSS, 2 + index) }
    requests = @r2.request_count

    output, status = run_task("r2:backfill")

    assert_nil status
    lines = output.lines.map(&:chomp)
    assert_equal 6, lines.size
    assert_includes lines, "r2:backfill DRY RUN table=shop_items to_move=1 bytes=#{ShopItem.where.not(image_content: nil).sum(:image_byte_size)} already_in_r2=0 corrupt=0"
    assert(lines.any? { |line| line.start_with?("r2:backfill DRY RUN table=boss_images to_move=2 ") })
    assert_match(/table=bosses_art to_move=0 bytes=0 already_in_r2=0 corrupt=0 duplicates_of_library=0\z/, lines.find { |line| line.include?("bosses_art") })
    assert_clean output
    assert_equal requests, @r2.request_count
    assert_equal 0, BossImage.where.not(storage_key: nil).count
    run = last_run("r2:backfill")
    assert_equal [ "ok", 3, 0 ], [ run.status, run.counts["to_move"], run.counts["applied"] ]
  end

  test "r2:backfill APPLY=1 needs one named table" do
    _, status = run_task("r2:backfill", apply: 1)
    assert_equal 1, status

    _, status = run_task("r2:backfill", apply: 1, table: "all")
    assert_equal 1, status

    _, status = run_task("r2:backfill", apply: 1, table: "nonsense")
    assert_equal 1, status
    assert_equal 0, @r2.request_count
  end

  test "r2:backfill TABLE=boss_images APPLY=1 moves that table only and prints the counts" do
    pg_row(ImageStore::Slots::SHOP, 1)
    boss = pg_row(ImageStore::Slots::BOSS, 2)

    output, status = run_task("r2:backfill", table: "boss_images", apply: 1)

    assert_nil status
    assert_equal "r2:backfill APPLIED table=boss_images moved=1 raced=0 failed=0 corrupt=0 verify_failed=0 remaining=0\n", output
    assert_not_nil state(boss).first
    assert_equal 0, ShopItem.where.not(image_storage_key: nil).count
    assert_clean output
    assert_equal [ "ok", 1, 1 ], [ last_run("r2:backfill").status, last_run("r2:backfill").counts["moved"], last_run("r2:backfill").counts["applied"] ]

    again, = run_task("r2:backfill", table: "boss_images", apply: 1)
    assert_equal "r2:backfill APPLIED table=boss_images moved=0 raced=0 failed=0 corrupt=0 verify_failed=0 remaining=0\n", again
  end

  test "r2:backfill LIMIT and BATCH resume" do
    Array.new(3) { |index| pg_row(ImageStore::Slots::BOSS, index + 1) }

    first, = run_task("r2:backfill", table: "boss_images", apply: 1, limit: 2, batch: 1)
    second, = run_task("r2:backfill", table: "boss_images", apply: 1, batch: 1)

    assert_includes first, "moved=2"
    assert_includes first, "remaining=1"
    assert_includes second, "moved=1"
    assert_includes second, "remaining=0"
  end

  test "r2:backfill APPLY=1 not configured prints the NAMES of what is missing and exits 1" do
    pg_row(ImageStore::Slots::BOSS, 1)
    ENV.delete("R2_BUCKET")

    output, status = run_task("r2:backfill", table: "boss_images", apply: 1)

    assert_equal 1, status
    assert_equal "r2:backfill FAIL not configured problems=R2_BUCKET\n", output
    assert_equal "failed", last_run("r2:backfill").status
  end

  test "r2:backfill stops and exits 1 when R2 keeps failing" do
    Array.new(6) { |index| pg_row(ImageStore::Slots::BOSS, index + 1) }
    @r2.fail_all(:put, status: 503)

    output, status = run_task("r2:backfill", table: "boss_images", apply: 1)

    assert_equal 1, status
    assert_includes output, "failed=5"
    assert_includes output, "STOPPED"
    assert_clean output
  end

  test "r2:backfill says so and exits 0 when another run holds the lock" do
    pg_row(ImageStore::Slots::BOSS, 1)
    other_session_holding("r2:backfill") do
      output, status = run_task("r2:backfill", table: "boss_images", apply: 1)

      assert_nil status
      assert_equal "r2:backfill already running\n", output
      assert_equal 0, BossImage.where.not(storage_key: nil).count
      assert_equal 1, last_run("r2:backfill").counts["skipped"]
    end
  end

  test "a bad number argument is refused" do
    _, status = run_task("r2:backfill", limit: "ten")
    assert_equal 1, status
  end

  # --- r2:verify and r2:restore ---------------------------------------------------------------------------------------------------------------

  test "r2:verify exits 0 when everything is fine and 1 when an object is missing" do
    both_row(ImageStore::Slots::BOSS, 1)

    output, status = run_task("r2:verify", table: "boss_images")
    assert_nil status
    assert_equal "r2:verify table=boss_images checked=1 ok=1 missing=0 size_mismatch=0 sha_mismatch=0 no_sha=0 failed=0\n", output

    @r2.reset!
    output, status = run_task("r2:verify", table: "boss_images", full: 1)
    assert_equal 1, status
    assert_includes output, "missing=1"
    assert_clean output
  end

  test "r2:restore is a dry run unless APPLY=1, and needs a table" do
    row = r2_row(ImageStore::Slots::BOSS, 1)

    _, status = run_task("r2:restore")
    assert_equal 1, status

    output, = run_task("r2:restore", table: "boss_images")
    assert_equal "r2:restore DRY RUN table=boss_images to_restore=1\n", output
    assert_nil bytes_of(row)

    output, status = run_task("r2:restore", table: "boss_images", apply: 1)
    assert_nil status
    assert_equal "r2:restore APPLIED table=boss_images restored=1 raced=0 corrupt=0 missing=0 failed=0 to_restore=0\n", output
    assert_equal row.bytes, bytes_of(row)
  end

  # --- r2:sweep -------------------------------------------------------------------------------------------------------------------------------

  test "r2:sweep is a dry run unless APPLY=1" do
    old_key = ImageStore::Keys.generate(:boss)
    @r2.put_directly(old_key, r2_webp(1), last_modified: 3.days.ago)

    output, status = run_task("r2:sweep")
    assert_nil status
    assert_equal "r2:sweep DRY RUN listed=1 young=0 unrecognised=0 referenced=0 pending=0 orphans=1\n", output
    assert_equal [ old_key ], @r2.keys
    assert_equal [ "ok", 1, 0 ], [ last_run("r2:sweep").status, last_run("r2:sweep").counts["orphans"], last_run("r2:sweep").counts["applied"] ]

    output, = run_task("r2:sweep", apply: 1)
    assert_equal "r2:sweep APPLIED listed=1 young=0 unrecognised=0 referenced=0 pending=0 orphans=1 deleted=1 failed=0\n", output
    assert_empty @r2.keys
    assert_clean output
  end

  test "r2:sweep prints BRAKE and exits 1 when it would delete too many, and FORCE=1 overrides" do
    26.times { @r2.put_directly(ImageStore::Keys.generate(:boss), r2_webp(1), last_modified: 3.days.ago) }

    output, status = run_task("r2:sweep", apply: 1)
    assert_equal 1, status
    assert_match(/\Ar2:sweep BRAKE orphans=26 listed=26: nothing was deleted/, output)
    assert_equal 26, @r2.keys.size

    _, status = run_task("r2:sweep", apply: 1, force: 1)
    assert_nil status
    assert_empty @r2.keys
  end

  test "r2:sweep without R2 configured skips (it is on a schedule, so that is not a failure)" do
    ENV.delete("R2_BUCKET")

    output, status = run_task("r2:sweep")

    assert_nil status
    assert_equal "r2:sweep not configured\n", output
    assert_equal "ok", last_run("r2:sweep").status
  end

  test "r2:sweep prints the code when the listing fails" do
    @r2.fail_all(:get, status: 503)

    output, status = run_task("r2:sweep")

    assert_equal 1, status
    assert_equal "r2:sweep FAIL code=server\n", output
  end

  # --- r2:status and the drain ----------------------------------------------------------------------------------------------------------------

  test "r2:status prints the same counts the admin page shows, and no setting" do
    pg_row(ImageStore::Slots::BOSS, 1)
    both_row(ImageStore::Slots::BOSS, 2)
    ImageStore::Deletions.enqueue([ ImageStore::Keys.generate(:ship) ])

    output, status = run_task("r2:status")

    assert_nil status
    assert_includes output, "r2:status configured=yes flag=off endpoint=local\n"
    assert_includes output, "r2:status table=boss_images total=2 in_r2=1 postgres_only=1 both=1 r2_only=0 percent_moved=50\n"
    assert_includes output, "r2:status deletions pending=1 stuck=0 oldest_minutes=0\n"
    assert_clean output
  end

  test "r2:drain retries a deletion that failed once the pause is over (r2:drain_deletions is the same task)" do
    stored = r2_put_picture(:ship, 1)
    ImageStore::Deletions.enqueue([ stored.key ])
    @r2.fail(:delete, status: 500, times: 3) # one attempt of the batch profile is three requests

    output, = run_task("r2:drain")
    assert_includes output, "done=0 failed=1"
    assert_equal [ stored.key ], @r2.keys

    output, = run_task("r2:drain")
    assert_includes output, "done=0 failed=0", "not due again yet"

    travel 3.minutes do
      output, = run_task("r2:drain_deletions")
      assert_includes output, "done=1 failed=0"
    end
    assert_empty @r2.keys
    assert_equal 0, R2Deletion.pending.count
  end

  private

  # A second database session holds the task's advisory lock for the block (the test's own session would be let in again by its own lock).
  def other_session_holding(task)
    info = ActiveRecord::Base.connection.raw_connection.conninfo_hash.slice(:host, :hostaddr, :port, :user, :password, :dbname).compact
    other = PG.connect(info)
    other.exec("SELECT pg_advisory_lock(#{Zlib.crc32("battletown:#{task}")})")
    yield
  ensure
    other&.close
  end
end
