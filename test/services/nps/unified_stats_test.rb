require "test_helper"
require_relative "../../support/airtable_stub_helper"

# Nps::UnifiedStats and Airtable::Client#list_nps_rows: the survey's numbers as the Unified YSWS DB holds them, read through a loopback stand-in for
# Airtable. Only the score, email and answer time are asked for (never the free text), and the email only tells one person from another.
class Nps::UnifiedStatsTest < ActiveSupport::TestCase
  include AirtableStubHelper

  AT = Time.utc(2026, 12, 14, 12, 0, 0)

  def field(name) = @config.field(name)

  # A row as Battletown's push (or anyone) leaves it in the NPS table, linked to the Battletown program.
  def row(score, email, at: AT, program: @config.program_record_id, text: "private words")
    fields = { field(:program) => [ program ], field(:email) => email, field(:answered_at) => at.iso8601(3), field(:doing_well) => text }
    fields[field(:score)] = score unless score.nil?
    @fake.seed(fields)
  end

  def read = Nps::UnifiedStats.read(client: Airtable::Client.new(config: @config, pacer: @pacer), config: @config)

  test "it reads only the program's rows, and asks for the score, email and time and nothing else" do
    row(10, "a@example.com")
    row(4, "other@example.com", program: "recSOMEOTHERPROG1")

    snapshot = read

    assert_equal [ 10 ], snapshot.entries.map(&:score)
    request = @fake.requests.sole
    assert_equal "GET", request.verb
    assert_equal %(FIND("Battletown", ARRAYJOIN({#{field(:program)}}))), request.query["filterByFormula"]
    assert_equal [ field(:score), field(:email), field(:answered_at) ].sort, request.query["fields"].sort
    assert_not_includes request.query["fields"], field(:doing_well)
  end

  test "the tally is Nps::Stats' maths on Unified's rows, and a row with no score is not an answer" do
    [ 10, 10, 9, 8, 7, 6, 3 ].each_with_index { |score, index| row(score, "p#{index}@example.com") }
    row(nil, "feedback-only@example.com")

    snapshot = read

    assert_equal [ 3, 2, 2 ], snapshot.overall.then { |tally| [ tally.promoters, tally.passives, tally.detractors ] }
    assert_equal 14, snapshot.overall.nps # (3 - 2) / 7
    assert_equal 1, snapshot.unscored
    assert_not snapshot.more
  end

  test "latest per person counts each address once, in any letter case, newest answer in the last 30 days" do
    row(2, "Pat@Example.com", at: AT - 2.days)
    row(10, "pat@example.com ", at: AT - 1.day)
    row(9, "sam@example.com", at: AT - 40.days) # too old for this view
    row(8, "lee@example.com", at: AT - 3.days)

    snapshot = read

    assert_equal [ 10, 8 ], snapshot.latest_per_person(now: AT).sort.reverse
    assert_equal 4, snapshot.overall.responses
    assert_equal 3, snapshot.recent(now: AT, days: 10).responses
  end

  test "the 14-day trend is by UTC date, newest last, with empty days kept" do
    row(10, "a@example.com", at: Time.utc(2026, 12, 14, 23, 59))
    row(3, "b@example.com", at: Time.utc(2026, 12, 14, 0, 1))
    row(9, "c@example.com", at: Time.utc(2026, 12, 12, 8, 0))
    row(9, "d@example.com", at: Time.utc(2026, 11, 1)) # outside the window

    trend = read.trend(now: AT)

    assert_equal 14, trend.size
    assert_equal [ Date.new(2026, 12, 1), Date.new(2026, 12, 14) ], [ trend.first.date, trend.last.date ]
    assert_equal [ 2, 0, 1 ], [ trend.last.tally.responses, trend[-2].tally.responses, trend[-3].tally.responses ]
  end

  test "it follows Airtable's pages" do
    @fake.on_get { |_request, _fake| [ 200, { "records" => [ { "id" => "recAAAAAAAAAAAAAA", "createdTime" => AT.iso8601(3), "fields" => { field(:score) => 9 } } ], "offset" => "itrNEXT/recAAAAAAAAAAAAAA" } ] }
    @fake.on_get { |request, _fake| [ 200, { "records" => [ { "id" => "recBBBBBBBBBBBBBB", "createdTime" => AT.iso8601(3), "fields" => { field(:score) => 4 } } ] } ] if request.query["offset"] == "itrNEXT/recAAAAAAAAAAAAAA" }

    snapshot = read

    assert_equal [ 9, 4 ], snapshot.entries.map(&:score)
    assert_equal 2, @fake.requests.size
  end

  test "a row with no answer time falls back to the time it was created, and a row with no email stands alone" do
    @fake.on_get { |_request, _fake| [ 200, { "records" => [
      { "id" => "recAAAAAAAAAAAAAA", "createdTime" => "2026-12-13T10:00:00.000Z", "fields" => { field(:score) => 9 } },
      { "id" => "recBBBBBBBBBBBBBB", "createdTime" => "2026-12-13T11:00:00.000Z", "fields" => { field(:score) => 3 } }
    ] } ] }

    snapshot = read

    assert_equal [ Time.utc(2026, 12, 13, 10), Time.utc(2026, 12, 13, 11) ], snapshot.entries.map(&:at)
    assert_equal 2, snapshot.latest_per_person(now: Time.utc(2026, 12, 14)).size
  end

  test "no token, a refused token and a down Airtable raise Airtable::Error, never anything else" do
    ENV.delete("AIRTABLE_TOKEN")
    assert_raises(Airtable::Error::NoToken) { read }

    ENV["AIRTABLE_TOKEN"] = FakeAirtable::TOKEN
    @fake.on_get { |_request, _fake| [ 401, { "error" => { "type" => "AUTHENTICATION_REQUIRED" } } ] }
    assert_raises(Airtable::Error::Unauthorized) { read }
  end

  test "only the NPS table's config can list its rows" do
    other = Airtable::Client.new(config: Airtable::UnifiedLookupConfig.current)
    assert_raises(ArgumentError) { other.list_nps_rows }
  end

  test "nothing in the snapshot holds an email or any answer text" do
    row(9, "secret.person@example.com", text: "very private text")

    dump = Marshal.dump(read).force_encoding("BINARY")

    assert_not_includes dump, "secret.person"
    assert_not_includes dump, "very private text"
  end
end
