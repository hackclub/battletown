require "test_helper"
require "rake"
require_relative "../../support/unified_airtable_helper"

# The possible-double-claim check (UnifiedYsws::DoubleClaim, UnifiedYsws::Lookup, Ships::ApprovalBlockers, Ships::Originality) against a loopback stand-in
# for the Unified table: the ship-21 shape (a different repository, the same playable link, another program's record approved after the window began), what
# ties a record to a ship, the window rule, our own program's rows, an outage, and that the cached verdict holds no email and no free text.
class UnifiedYsws::DoubleClaimTest < ActiveSupport::TestCase
  include UnifiedAirtableHelper

  L = UnifiedAirtableHelper::LOOKUP
  EMAIL = "zane.example@example.com".freeze
  OTHER_PROGRAM = "recSCRAPSV20000000".freeze
  SECRET_TEXT = "Hackatime projects submitted: ToolTest. This covers work from 2026-08-01 to 2026-12-13 (private words)".freeze

  setup do
    @lookup_current_was = Airtable::UnifiedLookupConfig.instance_variable_get(:@current)
    Airtable::UnifiedLookupConfig.instance_variable_set(:@current, @lookup_config)
    UnifiedYsws::DoubleClaim.searcher = nil # these tests go through the real client to the stand-in
    @player = unified_player(email: EMAIL)
    # Ship 21's shape: its own repository, the window 12/11 to 12/12, a Hackatime project called ToolTest.
    @ship = approved_ship(@player, repo: "https://github.com/zanethedev/tooltest", demo: "https://zanethedev.github.io/One-Thing", from: Date.new(2026, 12, 11),
                                   to: Date.new(2026, 12, 12), coded: 5 * 3600, approved: 5 * 3600, hackatime: [ "ToolTest" ], queued: false)
  end

  teardown { Airtable::UnifiedLookupConfig.instance_variable_set(:@current, @lookup_current_was) }

  def seed(program: OTHER_PROGRAM, name: "Scraps v2", code: "https://github.com/zanethedev/One-Thing", playable: "https://zanethedev.github.io/One-Thing/", approved: "2026-12-14",
           hours: 5.3, email: EMAIL, text: nil, description: nil, created: nil)
    fields = { L[:code_url] => code, L[:playable_url] => playable, L[:program] => [ program ], L[:program_name] => name, L[:approved_at] => approved, L[:hours] => hours,
               L[:email] => email, L[:hours_justification] => text, L[:description] => description, L[:created] => created }.compact
    @unified.seed(fields)
  end

  def verdict(force: true) = UnifiedYsws::DoubleClaim.check(@ship.reload, force: force)

  # Fresh each time: the verdict is cached for a few minutes, which a test of the cache itself looks at on its own.
  def blockers = Rails.cache.clear.then { Ships::ApprovalBlockers.call(@ship.reload).map(&:key) }

  test "ship 21: a different repository but the same playable link, approved by another program after the window began, is a possible double claim" do
    id = seed
    result = verdict

    assert_equal :checked, result.status
    claim = result.possible.sole
    assert_equal [ id, [ "Scraps v2" ], "2026-12-14", 5.3, [ "same playable link" ] ], [ claim.record_id, claim.programs, claim.approved_at, claim.hours, claim.ties ]
    assert_equal "Scraps v2 approved 5.3 hours on 12/14/2026 for the same playable link, after this ship's window began (12/11/2026), so the same time may already be paid for.",
                 claim.sentence(@ship.window_start_date)
    blocker = Ships::ApprovalBlockers.call(@ship).sole
    assert_equal [ "double_claim", true, claim.sentence(@ship.window_start_date) ], [ blocker.key, blocker.overridable, blocker.message ]
    assert_equal [ [ "Scraps v2 record in Airtable", "https://airtable.com/#{@lookup_config.base_id}/#{@lookup_config.table_id}/#{id}" ] ], blocker.links
    flags = Ships::Originality.call(@ship.reload, info: { fork: false })
    assert_equal "flagged", flags[:status]
    assert_match(/possible double claim: Scraps v2 approved 5\.3 hours on 12\/14\/2026 for the same playable link/, flags[:flags].sole)
  end

  test "the playable link is compared exactly after the search: lowercase, no scheme, no www, no query, no trailing slash; a longer link does not match" do
    seed(code: nil, playable: "HTTP://WWW.ZanetheDev.github.io/One-Thing/?utm=1#top", name: "Same")
    seed(code: nil, playable: "https://zanethedev.github.io/One-Thing-2", name: "Longer", email: "someone.else@example.com")

    assert_equal [ "Same" ], verdict.possible.map(&:program)
  end

  test "the same person whose justification names the ship's Hackatime project as a whole word is a possible double claim, whatever the repository and link" do
    seed(code: "https://github.com/zanethedev/other", playable: "https://other.example.org/x", text: SECRET_TEXT)

    claim = verdict.possible.sole
    assert_equal [ "same person and names the Hackatime project ToolTest" ], claim.ties
    assert_equal [ "double_claim" ], blockers
    assert_equal 0, verdict.recent
  end

  test "the Description counts too, in any letter case; a name that is only part of a longer word does not; names under three characters are ignored" do
    seed(code: nil, playable: nil, description: "made with TOOLTEST and love")
    assert_equal [ "same person and names the Hackatime project ToolTest" ], verdict.possible.sole.ties
    @unified.rows.clear

    seed(code: nil, playable: nil, text: "built ToolTesting and Tool and tooltests")
    assert_empty verdict.possible
    @unified.rows.clear
    @ship.update_columns(hackatime_projects: [ "Tool" ])
    seed(code: nil, playable: nil, text: "Tool", name: "Whole word")
    assert_equal [ "Whole word" ], verdict.possible.map(&:program), "Tool is a whole word here"
    @unified.rows.clear
    @ship.update_columns(hackatime_projects: [ "ab", "ToolTest" ])
    seed(code: nil, playable: nil, text: "ab ab ab")
    assert_empty verdict.possible, "a two-character name is ignored"
  end

  test "a name that is the start of a longer hyphenated or dotted name is not a tie; a name that ends a sentence still is" do
    seed(code: nil, playable: nil, text: "Hackatime Projects: ToolTest-WebOS 12/12/2026-12/18/2026")
    assert_empty verdict.possible, "ToolTest is only the front of ToolTest-WebOS"
    @unified.rows.clear

    seed(code: nil, playable: nil, text: "Hackatime Projects: ToolTest.github.io")
    assert_empty verdict.possible, "ToolTest is only the front of ToolTest.github.io"
    @unified.rows.clear

    seed(code: nil, playable: nil, text: "I worked on ToolTest-WebOS and ToolTest.", name: "Sentence")
    assert_equal [ "Sentence" ], verdict.possible.map(&:program), "ToolTest ends the sentence"
    @unified.rows.clear

    @ship.update_columns(hackatime_projects: [ "ToolTest-WebOS" ])
    seed(code: nil, playable: nil, text: "Hackatime Projects: ToolTest-WebOS 12/12/2026-12/18/2026", name: "Exact")
    assert_equal [ "Exact" ], verdict.possible.map(&:program), "an exact whole name is still a tie"
  end

  test "a named project whose own date range ended before the window began is not a possible double claim; a later or unparsable range still is" do
    seed(code: nil, playable: nil, text: "Hackatime Projects: ToolTest 10/12/2026-10/18/2026")
    assert_empty verdict.possible
    @unified.rows.clear

    seed(code: nil, playable: nil, text: "Hackatime Projects: Other 10/12/2026-10/18/2026, ToolTest 12/10/2026-12/12/2026", name: "Overlaps")
    assert_equal [ "Overlaps" ], verdict.possible.map(&:program)
    @unified.rows.clear

    seed(code: nil, playable: nil, text: "Hackatime Projects: ToolTest sometime in October", name: "No range")
    assert_equal [ "No range" ], verdict.possible.map(&:program)
  end

  test "the same person with unrelated text is information only: no blocker, a count of their other records since the window began" do
    seed(code: nil, playable: nil, text: "A game about frogs", name: "Other A")
    seed(code: nil, playable: nil, text: "Something else", name: "Other B", approved: "2026-12-12")
    seed(code: nil, playable: nil, text: "Old work", name: "Too old", approved: "2026-12-10")
    seed(code: nil, playable: nil, text: "Not ours to count", name: "Other C", email: "someone.else@example.com")

    result = verdict
    assert_empty result.claims
    assert_equal 2, result.recent
    assert_empty blockers
    notes = Ships::Originality.call(@ship.reload, info: { fork: false })
    assert_equal "clear", notes[:status]
    assert_includes notes[:notes], "This player also had 2 records approved in other programs since this ship's window began (12/11/2026)"
  end

  test "a record approved the day before the window began is not a double claim and gets the automatic sentence; one approved on the first day is a double claim" do
    seed(code: "https://github.com/zanethedev/tooltest", playable: nil, approved: "2026-12-10", name: "Earlier")

    result = verdict
    assert_empty result.possible
    assert_equal [ "same code URL" ], result.claims.sole.ties
    assert_empty blockers
    text = UnifiedYsws::Row.duplicate_justification(@ship, UnifiedYsws::DoubleClaim.lookup(@ship, email: EMAIL, client: Airtable::Client.new(config: @lookup_config, pacer: @pacer), config: @lookup_config))
    assert_includes text, "so time those records counted before then is not claimed again"
    @unified.rows.clear

    seed(code: "https://github.com/zanethedev/tooltest", playable: nil, approved: "2026-12-11", name: "First day")
    assert_equal [ "First day" ], verdict.possible.map(&:program)
    assert_equal [ "double_claim" ], blockers
  end

  test "a record with no approval date is judged by its created date, and one with no date at all is possible" do
    seed(approved: nil, created: "2026-12-01", name: "Created before")
    assert_empty verdict.possible
    @unified.rows.clear
    seed(approved: nil, created: "2026-12-13", name: "Created after")
    assert_equal [ "Created after" ], verdict.possible.map(&:program)
    assert_match(/has a record of 5\.3 hours with no approval date, added 12\/13\/2026 for the same playable link/, verdict.possible.sole.sentence(@ship.window_start_date))
    # Airtable always sends a created time, so "no date at all" is built by hand.
    record = { "id" => "recDATELESS0000000", "fields" => { L[:playable_url] => "https://zanethedev.github.io/One-Thing", L[:program] => [ OTHER_PROGRAM ], L[:program_name] => "No date" } }
    lookup = UnifiedYsws::Lookup.new([ record ], ship: @ship, key: nil, playable_key: "zanethedev.github.io/one-thing", email: EMAIL, config: @lookup_config)
    assert_equal [ [ "No date" ] ], lookup.possible.map(&:program_names)
  end

  test "Battletown's own program records are never another program's, and never counted as the player's recent records" do
    seed(program: @lookup_config.program_record_id, name: "Battletown")
    seed(program: @lookup_config.program_record_id, name: "Battletown", code: nil, playable: nil, text: "unrelated")

    result = verdict
    assert_empty result.claims
    assert_equal 0, result.recent
    assert_empty blockers
  end

  test "no token blocks approval only in production: elsewhere there is no blocker, and Originality still says the DB was not checked" do
    ENV.delete("AIRTABLE_TOKEN")
    assert_equal "no_token", verdict.reason
    assert_not Ships::ApprovalBlockers.enforce_without_token?, "the test environment is not production"
    assert_empty blockers
    assert_includes Ships::Originality.call(@ship, info: { fork: false })[:notes], "The Unified YSWS DB was not checked"

    # Production only, and only for the block: Rails.env is put back exactly as it was.
    stub_method(Rails, :env, -> { ActiveSupport::EnvironmentInquirer.new("production") }) do
      assert Ships::ApprovalBlockers.enforce_without_token?
      assert_equal [ "double_claim_unchecked" ], blockers
    end
    assert_not Rails.env.production?
    assert_empty @unified.requests
  end

  test "a check that cannot run is the double_claim_unchecked blocker, never an exception: a 5xx, a 429, a 422, a timeout" do
    { 500 => "server_error", 429 => "rate_limited", 422 => "invalid_request", :hang => "timeout" }.each do |status, code|
      2.times { @unified.on_post { status == :hang ? :hang : [ status, { "error" => "X" } ] } }
      result = verdict
      assert_equal [ code, true ], [ result.reason, result.unchecked? ], status.to_s
      assert_equal [ "double_claim_unchecked" ], blockers, status.to_s
      assert_equal 2, @unified.requests.size, "one request each"
      @unified.requests.clear
    end
    Rails.cache.clear
    @unified.on_post { [ 500, { "error" => "X" } ] }
    blocker = Ships::ApprovalBlockers.call(@ship.reload).sole
    assert_equal [ "double_claim_unchecked", "The Unified YSWS DB could not be checked for an earlier claim on this work. Try again, or type a reason to approve anyway.", true ],
                 [ blocker.key, blocker.message, blocker.overridable ]
    assert_includes Ships::Originality.call(@ship, info: { fork: false })[:notes], "The Unified YSWS DB was not checked"
  end

  test "the review path reads with short timeouts (3 s to open, 6 s to read) and the push and the audit with the config's own (5 s and 20 s)" do
    config = Airtable::UnifiedLookupConfig.from_hash(Rails.application.config_for(:airtable).fetch(:unified_lookup)) # the committed file, not this test's quick ones
    assert_equal [ 3, 6, 5, 20 ], [ config.review_open_timeout, config.review_read_timeout, config.open_timeout, config.read_timeout ]
    used = []
    spy = Class.new do
      define_method(:initialize) { |config:, sink:| (@config = config) && (@sink = sink) }
      define_method(:search_unified) { |**| @sink << [ @config.open_timeout, @config.read_timeout ] && [] }
    end
    searcher = ->(config) { spy.new(config: config, sink: used) }
    stub_method(Airtable::Client, :new, ->(config:, **) { searcher.call(config) }) do
      UnifiedYsws::DoubleClaim.check(@ship.reload, config: config)  # the review page and the approve request
      UnifiedYsws::DoubleClaim.check(@ship, force: true, config: config) # the push and the audit task
    end
    assert_equal [ [ 3, 6 ], [ 5, 20 ] ], used
  end

  test "a read that outlasts the review timeout is an unchecked verdict, kept for about half a minute, not a hang" do
    config = @lookup_config.with(read_timeout: 20, review_read_timeout: 1)
    @unified.on_post { :hang }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = UnifiedYsws::DoubleClaim.check(@ship.reload, config: config)
    assert_equal [ "timeout", true ], [ result.reason, result.unchecked? ]
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  end

  test "a search that fills lookup_max_records (100) or comes back with an offset is read as far as it goes, with a note, and is not paged" do
    assert_equal 100, Airtable::UnifiedLookupConfig.from_hash(Rails.application.config_for(:airtable).fetch(:unified_lookup)).lookup_max_records
    seed
    @unified.on_post { |_request, fake| [ 200, { "records" => fake.rows.first(1).map { |row| { "id" => row[:id], "createdTime" => "2026-12-14T10:00:00.000Z", "fields" => row[:fields] } }, "offset" => "itrNEXT/recNEXT" } ] }

    result = verdict

    assert_equal [ :checked, true ], [ result.status, result.more ]
    assert_equal "more than 100 records matched; only the first 100 were read", result.more_note
    assert_equal 1, @unified.searches.size, "the offset is not followed"
    assert_includes Ships::Originality.call(@ship, info: { fork: false }, lookup: ->(_ship) { result })[:notes], "more than 100 records matched; only the first 100 were read"
    assert_equal true, UnifiedYsws::DoubleClaim::Verdict.from_cache(result.to_cache).more

    @unified.rows.clear
    seed
    assert_not verdict.more, "a short answer with no offset carries no note"
  end

  test "one approval makes one Airtable request: the verdict is cached for a few minutes, an unchecked one only for about half a minute" do
    seed
    keys = -> { Ships::ApprovalBlockers.call(@ship.reload).map(&:key) }
    travel_to NOW do
      3.times { Ships::ApprovalBlockers.call(@ship.reload) }
      Ships::Originality.call(@ship, info: { fork: false })
      assert_equal 1, @unified.searches.size

      travel 4.minutes
      Ships::ApprovalBlockers.call(@ship)
      assert_equal 1, @unified.searches.size, "still cached"
      travel 2.minutes
      Ships::ApprovalBlockers.call(@ship)
      assert_equal 2, @unified.searches.size, "a fresh check after five minutes"

      Rails.cache.clear
      @unified.on_post { [ 500, { "error" => "X" } ] }
      assert_equal [ "double_claim_unchecked" ], keys.call
      travel 20.seconds
      assert_equal [ "double_claim_unchecked" ], keys.call
      assert_equal 3, @unified.searches.size, "the unchecked verdict is kept for a moment only"
      travel 15.seconds
      assert_equal [ "double_claim" ], keys.call, "try again works after half a minute"
      assert_equal 4, @unified.searches.size
    end
  end

  test "the cached verdict holds ids, program names, dates, hours and tie labels, and no email and no free text" do
    seed(text: SECRET_TEXT, description: "private description words")
    Ships::ApprovalBlockers.call(@ship)

    cached = Rails.cache.read(UnifiedYsws::DoubleClaim.send(:cache_key, @ship)).to_json
    assert_includes cached, "Scraps v2"
    assert_includes cached, "same playable link"
    [ EMAIL, "private words", "private description", "Hackatime projects submitted", "zanethedev", "zane" ].each { |secret| assert_not_includes cached.downcase, secret.downcase, secret }
    assert_equal %w[approved_at created_at hours kinds phrases possible programs ranges record_id same_person ties unranged], UnifiedYsws::DoubleClaim.check(@ship).to_cache["claims"].sole.keys.sort
    assert_equal [ "reason", "recent", "status", "claims", "more" ].sort, UnifiedYsws::DoubleClaim.check(@ship).to_cache.keys.sort
  end

  test "the search sends the email only in the body, and the player is never named in a log line" do
    seed
    log = r2_capture_log { verdict }

    search = @unified.searches.sole
    assert_empty search.query
    assert_includes search.json["filterByFormula"], %(LOWER({Email}) = "#{EMAIL}")
    assert_not_includes log, EMAIL
    assert_equal [], @unified.violations
  end

  test "a ship with no code URL key, playable link or usable email asks nothing and is clear" do
    @ship.update_columns(snapshot_edits: { "repo_url" => "https://x.io/a", "demo_url" => "" })
    @player.update_columns(email: nil)

    assert_equal :checked, verdict.status
    assert_empty @unified.requests
  end

  test "rake unified:audit_double_claims: one line per submitted or approved ship, a totals line, no email, nothing written, the cache untouched" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("unified:audit_double_claims")
    seed
    clear = approved_ship(unified_player(email: "calm.example@example.com"), repo: "https://github.com/octo/calm", demo: "https://calm.example.org/x", hackatime: [ "calm" ], queued: false)
    submitted = approved_ship(unified_player(email: "wait.example@example.com"), repo: "https://github.com/octo/waiting", demo: "https://wait.example.org/x", queued: false)
    submitted.update_columns(status: "submitted", approved_seconds: nil, reviewed_at: nil, reviewer_id: nil)
    rows_before = [ UnifiedAirtablePush.count, Ship.count ]
    cache_key = UnifiedYsws::DoubleClaim.send(:cache_key, @ship)
    Rails.cache.write(cache_key, UnifiedYsws::DoubleClaim::Verdict.unchecked("stale").to_cache)

    out, = capture_io { Rake::Task["unified:audit_double_claims"].tap(&:reenable).invoke }

    lines = out.lines.map(&:chomp)
    assert_equal "ship #{@ship.id} approved 12/11/2026-12/12/2026: possible double claim #{@unified.rows.first[:id]} Scraps v2, approved 2026-12-14, 5.3 hours, same playable link", lines.first
    assert_equal "ship #{clear.id} approved 11/20/2026-11/24/2026: clear", lines.second
    assert_equal "ship #{submitted.id} submitted 11/20/2026-11/24/2026: clear", lines.third
    assert_equal "unified:audit_double_claims ships=3 clear=2 possible_double_claims=1 not_checked=0", lines.last
    assert_equal 4, lines.size
    assert_not_includes out, "example.com"
    assert_equal rows_before, [ UnifiedAirtablePush.count, Ship.count ]
    assert_equal 3, @unified.searches.size, "every ship read fresh (the stale cached verdict was ignored)"
    assert_equal "stale", Rails.cache.read(cache_key)["reason"], "and the cache was left alone"
    assert_empty @unified.violations

    @unified.on_post { |_request, fake| [ 200, { "records" => [], "offset" => "itrNEXT/recNEXT" } ] }
    out, = capture_io { Rake::Task["unified:audit_double_claims"].tap(&:reenable).invoke }
    assert_includes out, "ship #{@ship.id} approved 12/11/2026-12/12/2026: clear (more than 100 records matched; only the first 100 were read)"

    ENV.delete("AIRTABLE_TOKEN")
    out, = capture_io { Rake::Task["unified:audit_double_claims"].tap(&:reenable).invoke }
    assert_includes out, "ship #{@ship.id} approved 12/11/2026-12/12/2026: not checked (no_token)"
    assert_includes out.lines.last, "ships=3 clear=0 possible_double_claims=0 not_checked=3"
  end
end
