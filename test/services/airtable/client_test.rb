require "test_helper"
require_relative "../../support/airtable_stub_helper"

# The Airtable client against a loopback stand-in (real Net::HTTP, real sockets): what it sends, what each answer becomes, and that the
# token never leaves the Authorization header. Never the real Airtable.
class Airtable::ClientTest < ActiveSupport::TestCase
  include AirtableStubHelper

  def client(**options) = Airtable::Client.new(config: @config, pacer: @pacer, **options)

  def row(score = 9) = { @config.field(:score) => score, @config.field(:program) => [ @config.program_record_id ] }

  test "a create sends one POST with typecast off, field ids as keys and the token as a bearer header, and returns the new ids in order" do
    ids = client.create_records([ row(9), row(0) ])

    request = @fake.creates.sole
    assert_equal [ "POST", "/v0/#{@config.base_id}/#{@config.table_id}" ], [ request.verb, request.path ]
    assert_equal "Bearer #{FakeAirtable::TOKEN}", request.headers["authorization"]
    assert_equal false, request.json["typecast"]
    assert_equal [ 9, 0 ], request.records.map { |record| record["fields"][@config.field(:score)] }
    assert_equal %w[rec00000000000001 rec00000000000002], ids
    assert_equal ids, @fake.rows.map { |stored| stored[:id] }
  end

  test "ten rows go in one request, and eleven are refused before anything is sent" do
    assert_equal 10, client.create_records(Array.new(10) { row }).size
    assert_equal 1, @fake.creates.size

    assert_raises(ArgumentError) { client.create_records(Array.new(11) { row }) }
    assert_raises(ArgumentError) { client.create_records([]) }
    assert_equal 1, @fake.requests.size
  end

  test "429 carries Retry-After in seconds, clamped, or nothing" do
    @fake.on_post { |_r, _f| [ 429, { "error" => "RATE_LIMIT_REACHED" }, { "Retry-After" => "7" } ] }
    @fake.on_post { |_r, _f| [ 429, { "error" => "RATE_LIMIT_REACHED" } ] }
    @fake.on_post { |_r, _f| [ 429, {}, { "Retry-After" => "999999" } ] }

    waits = 3.times.map { assert_raises(Airtable::Error::RateLimited) { client.create_records([ row ]) }.retry_after }
    assert_equal [ 7, nil, 3600 ], waits
    assert_empty @fake.rows
  end

  test "each answer becomes an error with a short code and a fact about whether the request may have landed" do
    {
      [ 401, { "error" => { "type" => "AUTHENTICATION_REQUIRED" } } ] => [ Airtable::Error::Unauthorized, "unauthorized", false ],
      [ 403, { "error" => { "type" => "INVALID_PERMISSIONS_OR_MODEL_NOT_FOUND" } } ] => [ Airtable::Error::Unauthorized, "unauthorized", false ],
      [ 404, { "error" => "NOT_FOUND" } ] => [ Airtable::Error::NotFound, "not_found", false ],
      [ 422, { "error" => { "type" => "UNKNOWN_FIELD_NAME", "message" => "Unknown field name: fldSecret" } } ] => [ Airtable::Error::InvalidRequest, "unknown_field", false ],
      [ 422, { "error" => { "type" => "INVALID_VALUE_FOR_COLUMN", "message" => "Field x cannot accept the value player@example.com" } } ] => [ Airtable::Error::InvalidRequest, "invalid_value", false ],
      [ 422, { "error" => { "type" => "SOMETHING_NEW" } } ] => [ Airtable::Error::InvalidRequest, "invalid_request", false ],
      [ 413, "not json" ] => [ Airtable::Error::InvalidRequest, "invalid_request", false ],
      [ 500, { "error" => "SERVER" } ] => [ Airtable::Error::ServerError, "server_error", true ],
      [ 503, "" ] => [ Airtable::Error::ServerError, "server_error", true ],
      [ 302, "" ] => [ Airtable::Error::ServerError, "unexpected_status", true ]
    }.each do |(status, body), (klass, code, ambiguous)|
      @fake.on_post { |_r, _f| [ status, body ] }
      error = assert_raises(klass, "status #{status}") { client.create_records([ row ]) }
      assert_equal [ code, ambiguous ], [ error.code, error.ambiguous? ], "status #{status}"
      assert_not_includes error.message, "player@example.com", "an error never quotes what Airtable said"
      assert_not_includes error.message, "fldSecret"
    end
  end

  test "a 200 that is not the records we sent is an ambiguous failure, not a success" do
    [ "not json", {}.to_json, { "records" => [] }, { "records" => [ { "id" => "nope" } ] } ].each do |body|
      @fake.on_post { |_r, _f| [ 200, body ] }
      error = assert_raises(Airtable::Error::ServerError) { client.create_records([ row ]) }
      assert_equal [ "bad_response", true ], [ error.code, error.ambiguous? ]
    end
  end

  test "a read timeout is ambiguous: the row may have been stored" do
    @fake.on_post { |request, fake| fake.store(request) && :hang }
    slow = Airtable::Client.new(config: @config.with(read_timeout: 0.3), pacer: @pacer)

    error = assert_raises(Airtable::Error::Timeout) { slow.create_records([ row ]) }
    assert_equal [ "timeout", true ], [ error.code, error.ambiguous? ]
    assert_equal 1, @fake.rows.size
  end

  test "a connection that drops before an answer is ambiguous too" do
    @fake.on_post { |_r, _f| :drop }

    error = assert_raises(Airtable::Error) { client.create_records([ row ]) }
    assert error.ambiguous?
    assert_includes %w[connection_lost timeout], error.code
  end

  test "a connection refused is a definite failure: nothing was sent" do
    @fake.stop
    error = assert_raises(Airtable::Error::ConnectionFailed) { client.create_records([ row ]) }
    assert_equal [ "connection_failed", false ], [ error.code, error.ambiguous? ]
  end

  test "with no token nothing is sent at all" do
    ENV.delete("AIRTABLE_TOKEN")

    assert_raises(Airtable::Error::NoToken) { Airtable::Client.new(config: @config, pacer: @pacer).create_records([ row ]) }
    assert_raises(Airtable::Error::NoToken) { Airtable::Client.new(config: @config, pacer: @pacer).find_by_marker("bt-nps-abc") }
    assert_empty @fake.requests
  end

  test "AIRTABLE_TOKEN is the only name the token is read from: the old names are ignored" do
    ENV.delete("AIRTABLE_TOKEN")
    ENV["AIRTABLE_NPS_TOKEN"] = FakeAirtable::TOKEN
    ENV["AIRTABLE_API_KEY"] = FakeAirtable::TOKEN

    assert_not Airtable::Client.token?
    assert_raises(Airtable::Error::NoToken) { client.create_records([ row ]) }
  ensure
    ENV.delete("AIRTABLE_NPS_TOKEN")
    ENV.delete("AIRTABLE_API_KEY")
  end

  test "a token pasted with a trailing newline or spaces still works, and is never sent with them" do
    ENV["AIRTABLE_TOKEN"] = "  #{FakeAirtable::TOKEN}\n"

    assert_equal 1, client.create_records([ row ]).size
    assert_equal "Bearer #{FakeAirtable::TOKEN}", @fake.creates.last.headers["authorization"]
  end

  test "a blank token counts as no token" do
    ENV["AIRTABLE_TOKEN"] = " \n"
    assert_not Airtable::Client.token?
  end

  test "a redirect is never followed: the token stays with the host it was meant for" do
    @fake.on_post { |_request, _fake| [ 307, {}, { "Location" => "http://127.0.0.1:1/elsewhere" } ] }

    error = assert_raises(Airtable::Error) { client.create_records([ row ]) }
    assert_equal "unexpected_status", error.code
    assert_predicate error, :ambiguous?
    assert_equal 1, @fake.requests.size
  end

  test "only https, except to this very machine" do
    assert_raises(ArgumentError) { Airtable::Client.new(config: @config.with(base_url: "http://api.airtable.com")) }
    assert_raises(ArgumentError) { Airtable::Client.new(config: @config.with(base_url: "ftp://api.airtable.com")) }
    assert Airtable::Client.new(config: @config.with(base_url: "https://api.airtable.com"))
    assert Airtable::Client.new(config: @config.with(base_url: "http://127.0.0.1:9"))
  end

  test "the lookup is one read-only GET asking for the marker field alone, and it finds the row it made" do
    marker = "bt-nps-3f9a1c2b7d4e8a60"
    id = client.create_records([ row.merge(@config.field(:marker) => "battletown,#{marker}") ]).sole

    assert_equal id, client.find_by_marker(marker)
    assert_nil client.find_by_marker("bt-nps-0000000000000000")

    lookup = @fake.lookups.first
    assert_equal "GET", lookup.verb
    assert_nil lookup.body.presence
    assert_equal %(FIND("#{marker}", {Tags (Comma Separated)})), lookup.query["filterByFormula"]
    assert_equal [ "1", "true", [ @config.field(:marker) ] ], [ lookup.query["maxRecords"], lookup.query["returnFieldsByFieldId"], lookup.query["fields"] ]
    assert_equal 1, @fake.creates.size
  end

  test "a lookup with a marker that could break the formula, or with no marker field mapped, is refused before the network" do
    assert_raises(ArgumentError) { client.find_by_marker('x"), {Name}') }
    assert_raises(ArgumentError) { Airtable::Client.new(config: @config.with(fields: @config.fields.except(:marker)), pacer: @pacer).find_by_marker("bt-nps-abc") }
    assert_empty @fake.requests
  end

  test "the client can create, look up, update NPS rows and sync Loops users, and has no other way to talk to Airtable" do
    # Creating, updating an NPS row, and read-only calls: the NPS marker look-up, the Unified push's exact Ship ID and code URL look-ups, the
    # approved-projects listing, the NPS table's listing for /admin/nps (list_nps_rows) and an attachment download (YswsImport), and the one upsert (the Loops users table, Loops::UserSync).
    assert_equal %i[create_records download_attachment find_by_code_url find_by_field_value find_by_marker find_by_text inspect list_nps_rows list_program_rows search_unified sync_contacts update_records].sort,
                 (Airtable::Client.public_instance_methods(false)).sort
    assert_equal %w[GET POST PATCH], Airtable::Client::VERBS

    %w[PUT DELETE HEAD OPTIONS].each do |verb|
      assert_raises(ArgumentError) { client.send(:send_request, verb) }
    end
    assert_empty @fake.requests
  end

  # --- updates (NPS rows only) ---

  test "an update sends one PATCH of the named rows with typecast off and only the fields given, and Airtable keeps the rest" do
    id = client.create_records([ row(9) ]).sole
    assert_equal [ id ], client.update_records(id => { @config.field(:score) => 4, @config.field(:improve) => "More bosses / faster pages" })

    request = @fake.updates.sole
    assert_equal [ "PATCH", "/v0/#{@config.base_id}/#{@config.table_id}" ], [ request.verb, request.path ]
    assert_equal "Bearer #{FakeAirtable::TOKEN}", request.headers["authorization"]
    assert_equal false, request.json["typecast"]
    assert_equal [ { "id" => id, "fields" => { @config.field(:score) => 4, @config.field(:improve) => "More bosses / faster pages" } } ], request.records
    stored = @fake.rows.sole[:fields]
    assert_equal [ 4, [ @config.program_record_id ] ], stored.values_at(@config.field(:score), @config.field(:program))
  end

  test "an update may change only the answer's fields, of at most ten rows named by record id, and is refused before the network otherwise" do
    id = "rec#{'A' * 14}"
    [ { id => { @config.field(:email) => "x@example.com" } }, { id => { @config.field(:program) => [ "recB" ] } }, { id => { @config.field(:marker) => "x" } },
      { id => {} }, { "not-a-record" => { @config.field(:score) => 3 } }, {}, Array.new(11) { |i| [ "rec#{i.to_s.rjust(14, '0')}", { @config.field(:score) => 1 } ] }.to_h,
      [ [ id, { @config.field(:score) => 1 } ] ] ].each do |changes|
      assert_raises(ArgumentError, changes.inspect) { client.update_records(changes) }
    end
    assert_empty @fake.requests
  end

  test "only the NPS table's config can update, and only its records path: the submission and lookup tables, and any other path, are refused" do
    id = "rec#{'A' * 14}"
    assert_raises(ArgumentError) { client.send(:send_request, "PATCH", body: "{}", path: "/v0/#{@config.base_id}/tbl#{'Z' * 14}") }
    assert_raises(ArgumentError) { client.send(:send_request, "PATCH", body: "{}", query: "x=1") }
    [ Airtable::SubmissionConfig.current.with(base_id: "app#{'S' * 14}", table_id: "tbl#{'S' * 14}", base_url: @fake.url), Airtable::UnifiedLookupConfig.current.with(base_url: @fake.url) ].each do |other|
      other_client = Airtable::Client.new(config: other, pacer: @pacer)
      assert_raises(ArgumentError) { other_client.update_records(id => { "fldWbHGO7UQUkYtYu" => 1 }) }
      assert_raises(ArgumentError) { other_client.send(:send_request, "PATCH", body: "{}") }
    end
    assert_empty @fake.requests
  end

  test "an update of a row that is not in the table is row_missing (that row, not the table), and the other refusals map as for a create" do
    @fake.on_patch { |_r, _f| [ 404, { "error" => { "type" => "MODEL_ID_NOT_FOUND" } } ] }
    @fake.on_patch { |_r, _f| [ 404, { "error" => "NOT_FOUND" } ] }
    @fake.on_patch { |_r, _f| [ 429, {}, { "Retry-After" => "3" } ] }
    @fake.on_patch { |_r, _f| [ 503, {} ] }
    changes = { "rec#{'A' * 14}" => { @config.field(:score) => 2 } }

    assert_equal "row_missing", assert_raises(Airtable::Error::InvalidRequest) { client.update_records(changes) }.code
    assert_raises(Airtable::Error::NotFound) { client.update_records(changes) }
    assert_equal 3, assert_raises(Airtable::Error::RateLimited) { client.update_records(changes) }.retry_after
    assert assert_raises(Airtable::Error::ServerError) { client.update_records(changes) }.ambiguous?
    assert_equal "row_missing", assert_raises(Airtable::Error::InvalidRequest) { client.update_records(changes) }.code, "the stand-in's own answer for an unknown row"
  end

  test "a create refused with a missing-row type is still a plain invalid request" do
    @fake.on_post { |_r, _f| [ 404, { "error" => { "type" => "MODEL_ID_NOT_FOUND" } } ] }
    assert_raises(Airtable::Error::NotFound) { client.create_records([ row ]) }
  end

  test "the token is in no error, no inspect and no log line, whatever went wrong" do
    log = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log)
    errors = []
    [ [ 401, {} ], [ 404, {} ], [ 422, {} ], [ 429, {} ], [ 500, {} ], [ 200, "junk" ] ].each do |status, body|
      @fake.on_post { |_r, _f| [ status, body ] }
      errors << (assert_raises(Airtable::Error) { client.create_records([ row ]) })
    end
    @fake.on_post { |request, fake| fake.store(request) && :hang }
    errors << assert_raises(Airtable::Error) { Airtable::Client.new(config: @config.with(read_timeout: 0.3), pacer: @pacer).create_records([ row ]) }
    @fake.stop
    errors << assert_raises(Airtable::Error) { client.create_records([ row ]) }

    errors.each do |error|
      [ error.message, error.inspect, error.code, error.backtrace.to_a.join, error.full_message ].each { |text| assert_not_includes text, FakeAirtable::TOKEN }
    end
    assert_not_includes client.inspect, FakeAirtable::TOKEN
    assert_not_includes log.string, FakeAirtable::TOKEN
  ensure
    Rails.logger = original
  end

  test "the pacer keeps requests the configured time apart, and waits only for what is left" do
    now = 100.0
    waits = []
    pacer = Airtable::Pacer.new(0.25, clock: -> { now }, sleeper: ->(seconds) { waits << seconds.round(3); now += seconds })

    pacer.wait!             # the first goes at once
    now += 0.1
    pacer.wait!             # 0.15 s left
    now += 1.0
    pacer.wait!             # long enough since: no wait
    assert_equal [ 0.15 ], waits
  end

  test "real requests through the shared pacer are at least the interval apart" do
    paced = Airtable::Pacer.new(0.15)
    client = Airtable::Client.new(config: @config, pacer: paced)

    3.times { client.create_records([ row ]) }

    gaps = @fake.requests.map(&:at).each_cons(2).map { |first, second| second - first }
    assert gaps.all? { |gap| gap >= 0.14 }, "requests came #{gaps.map { |gap| gap.round(3) }} seconds apart"
  end
end
