require "test_helper"
require_relative "../../support/unified_airtable_helper"

# The `unified_submissions:` and `unified_lookup:` parts of config/airtable.yml, the two reads the push makes with them, and the Hack Club Auth
# identity reader.
class Airtable::UnifiedConfigsTest < ActiveSupport::TestCase
  include UnifiedAirtableHelper

  F = UnifiedAirtableHelper::FIELD
  L = UnifiedAirtableHelper::LOOKUP

  def raw = YAML.safe_load_file(Rails.root.join("config/airtable.yml"), aliases: true).dig("shared", "unified_submissions").deep_symbolize_keys

  # The ids as the owner has them before making the base: every one blank. Built here, not read from the committed file, so pasting the real
  # ids into config/airtable.yml changes no test.
  def blank_raw = raw.merge(base_id: "", table_id: "", fields: Airtable::SubmissionConfig::LOGICAL_FIELDS.index_with(""))

  test "a blank submission config loads, is not configured, says which ids are missing, and no client can be built with it" do
    config = Airtable::SubmissionConfig.from_hash(blank_raw)

    assert_not config.configured?
    assert_equal [ "base_id", "table_id", *(Airtable::SubmissionConfig::LOGICAL_FIELDS - Airtable::SubmissionConfig::OPTIONAL_FIELDS).map(&:to_s) ], config.blanks
    assert_equal [ "table_id", "code_url" ], Airtable::SubmissionConfig.from_hash(blank_raw.merge(base_id: "appTESTSUBMISSION",
                                                                                                    fields: SUBMISSION_FIELDS.merge(code_url: ""))).blanks
    assert_empty Airtable::SubmissionConfig.from_hash(blank_raw.merge(base_id: "appTESTSUBMISSION", table_id: "tblTESTSUBMISSION",
                                                                      fields: SUBMISSION_FIELDS.merge(ship_id: ""))).blanks, "the Ship ID column is optional"
    assert @config.configured?, "the test's made-up ids fill every blank"
    assert_raises(ArgumentError) { Airtable::Client.new(config: config) }
  end

  test "the committed config: the live base and table, complete rows created ticked, incomplete rows never sent, no Ship ID column, configured" do
    committed = Airtable::SubmissionConfig.from_hash(raw)

    assert_equal [ "appLrhe5U9KVflXZJ", "tblLZOAyrtB5c6mhO" ], [ committed.base_id, committed.table_id ]
    assert_equal true, committed.tick_submit
    assert_equal false, committed.allow_incomplete
    assert_nil committed.field(:ship_id)
    assert_equal "fldsp3y7mb7UqhzZg", committed.field(:justification_additional)
    assert_equal "fldo5oextCJ5SwRPN", committed.field(:submit_to_unified)
    assert committed.configured?
    assert_empty committed.blanks
  end

  test "the committed config file has exactly the documented keys, each id blank or well formed (it does not have to be blank)" do
    committed = Airtable::SubmissionConfig.from_hash(raw) # raises on any id that does not look like one

    assert_equal Airtable::SubmissionConfig::LOGICAL_FIELDS.map(&:to_s).sort, raw[:fields].keys.map(&:to_s).sort
    optional = Airtable::SubmissionConfig::OPTIONAL_FIELDS.map(&:to_s)
    assert_equal (committed.blanks - %w[base_id table_id]).sort, (raw[:fields].select { |_, id| id.to_s.strip.empty? }.keys.map(&:to_s) - optional).sort
    assert_equal false, committed.allow_incomplete, "incomplete rows are never sent unless the owner decides otherwise"
  end

  test "every field has its exact name for the setup spec, and a filled-in id that does not look like one fails at load" do
    assert_equal Airtable::SubmissionConfig::LOGICAL_FIELDS.sort, Airtable::SubmissionConfig::FIELD_NAMES.keys.sort
    assert_equal "Battletown Ship ID", Airtable::SubmissionConfig::FIELD_NAMES[:ship_id]
    assert_equal "Automation - Submit to Unified YSWS", Airtable::SubmissionConfig::FIELD_NAMES[:submit_to_unified]
    assert_raises(ArgumentError) { Airtable::SubmissionConfig.from_hash(raw.merge(base_id: "Battletown")) }
    assert_raises(ArgumentError) { Airtable::SubmissionConfig.from_hash(raw.merge(fields: raw[:fields].merge(email: "Email"))) }
    assert_raises(ArgumentError) { Airtable::SubmissionConfig.from_hash(raw.merge(fields: raw[:fields].except(:code_url))) }
    assert_raises(KeyError) { Airtable::SubmissionConfig.from_hash(raw.except(:tick_submit)) }
    assert_raises(ArgumentError) { Airtable::SubmissionConfig.from_hash(raw.merge(min_interval_seconds: 0.1)) }
    assert_raises(ArgumentError) { Airtable::SubmissionConfig.from_hash(raw.merge(batch_size: 2)) }
  end

  test "the lookup config: the Unified base and Approved Projects table, read only" do
    config = Airtable::UnifiedLookupConfig.current

    assert_equal [ "app3A5kJwYqxMLOgh", "tblzWWGUYHVH7Zyqf", "rech8dLRbNGPINPAE" ], [ config.base_id, config.table_id, config.program_record_id ]
    assert config.read_only?
    assert_raises(ArgumentError) { Airtable::Client.new(config: @lookup_config, pacer: @pacer).create_records([ { L[:code_url] => "https://x.example" } ]) }
    assert_empty @unified.requests, "refused before the network"
  end

  test "find_by_field_value: an exact GET by field id, the value escaped, only that field asked back; nothing but keys allowed" do
    @fake.seed(F[:ship_id] => "ship-42", F[:email] => "pat.example@example.com")
    @fake.seed(F[:ship_id] => "ship-420")
    client = Airtable::Client.new(config: @config, pacer: @pacer)

    assert_equal 1, client.find_by_field_value(:ship_id, "ship-42").size
    request = @fake.lookups.sole
    assert_equal %({#{F[:ship_id]}} = "ship-42"), request.query["filterByFormula"]
    assert_equal [ F[:ship_id] ], request.query["fields"]
    [ %(ship-1" OR TRUE()), "ship_1", "" ].each { |value| assert_raises(ArgumentError, value) { client.find_by_field_value(:ship_id, value) } }
    assert_raises(ArgumentError) { client.find_by_field_value(:nope, "ship-1") }
  end

  test "find_by_text: a FIND on the field id, only that field asked back; bad markers and unmapped fields refused" do
    @fake.seed(F[:justification_additional] => "Reviewed.\nBattletown reference: ship-42-bt.", F[:email] => "pat.example@example.com")
    @fake.seed(F[:justification_additional] => "Battletown reference: ship-420-bt.")
    client = Airtable::Client.new(config: @config, pacer: @pacer)

    assert_equal 1, client.find_by_text(:justification_additional, "ship-42-bt").size
    request = @fake.lookups.sole
    assert_equal %(FIND("ship-42-bt", {#{F[:justification_additional]}})), request.query["filterByFormula"]
    assert_equal [ F[:justification_additional] ], request.query["fields"]
    assert_equal "2", request.query["maxRecords"]
    assert_equal "true", request.query["returnFieldsByFieldId"]
    assert_empty client.find_by_text(:justification_additional, "ship-4-bt"), "ship-4-bt is not inside ship-42-bt"
    [ %(ship-1-bt"), "SHIP-1-BT", "ship_1", "" ].each { |value| assert_raises(ArgumentError, value) { client.find_by_text(:justification_additional, value) } }
    assert_raises(ArgumentError) { client.find_by_text(:nope, "ship-1-bt") }
    unmapped = Airtable::Client.new(config: @config.with(fields: @config.fields.except(:justification_additional)), pacer: @pacer)
    assert_raises(ArgumentError) { unmapped.find_by_text(:justification_additional, "ship-1-bt") }
    assert_raises(ArgumentError) { Airtable::Client.new(config: @lookup_config, pacer: @pacer).find_by_text(:nope, "ship-1-bt") }
    assert_empty @unified.requests, "refused before the network"
  end

  test "find_by_code_url refuses a key that could break the formula" do
    client = Airtable::Client.new(config: @lookup_config, pacer: @pacer)

    [ %(github.com/a"b/c), "github.com/a}b/c", "short" ].each { |key| assert_raises(ArgumentError, key) { client.find_by_code_url(key) } }
    assert_empty @unified.requests
  end

  test "search_unified is ONE read-only POST of the formula in the body to the table's listRecords path: code URL, playable link, email, by field id" do
    @unified.seed(L[:code_url] => "https://github.com/octo/space-farm", L[:email] => "pat@example.com", L[:program_name] => "Other", L[:description] => "text")
    client = Airtable::Client.new(config: @lookup_config, pacer: @pacer)

    rows = client.search_unified(code_key: "github.com/octo/space-farm", playable_key: "octo.example.org/space-farm", email: "  Pat@Example.com ")

    request = @unified.requests.sole
    assert_equal [ "POST", "#{@lookup_config.records_path}/listRecords" ], [ request.verb, request.path ]
    assert_empty request.query, "nothing, the email least of all, is in the URL"
    assert_equal %(OR(FIND("github.com/octo/space-farm", LOWER({Code URL})), FIND("octo.example.org/space-farm", LOWER({Playable URL})), LOWER({Email}) = "pat@example.com")),
                 request.json["filterByFormula"]
    assert_equal [ @lookup_config.lookup_max_records, true, @lookup_config.fields.values.sort ], [ request.json["maxRecords"], request.json["returnFieldsByFieldId"], request.json["fields"].sort ]
    assert_equal [ "Bearer #{FakeAirtable::TOKEN}", "application/json" ], request.headers.values_at("authorization", "content-type")
    assert_equal [ "createdTime", "fields", "id" ], rows.sole.keys.sort
    assert_equal [ "Other" ], rows.sole["fields"].values_at(L[:program_name])
    assert_equal 1, @unified.rows.size, "nothing was added"
    assert_empty @unified.violations
  end

  test "search_unified leaves out a term it was not given, and finds an email match alone" do
    @unified.seed(L[:email] => "pat@example.com")
    client = Airtable::Client.new(config: @lookup_config, pacer: @pacer)

    assert_equal 1, client.search_unified(email: "pat@example.com").size
    assert_equal %(OR(LOWER({Email}) = "pat@example.com")), @unified.searches.last.json["filterByFormula"]
    assert_empty client.search_unified(playable_key: "octo.example.org/space-farm")
    assert_equal %(OR(FIND("octo.example.org/space-farm", LOWER({Playable URL})))), @unified.searches.last.json["filterByFormula"]
  end

  test "search_unified refuses a value that could end the string or break the formula, and a search with nothing to look for: nothing is sent" do
    client = Airtable::Client.new(config: @lookup_config, pacer: @pacer)

    [ %(pat"@example.com), "pat@example.com\\", "pa{t}@example.com", "pat @example.com", "pat@example", "pat@exa\nmple.com", %(a'b@example.com), "x" * 70 + "@example.com" ].each do |email|
      assert_raises(ArgumentError, email) { client.search_unified(email: email) }
    end
    [ %(github.com/a"b/c), "github.com/a}b/c", "short", "github.com/a b/c", "Github.com/UPPER/case" ].each do |key|
      assert_raises(ArgumentError, key) { client.search_unified(code_key: key) }
      assert_raises(ArgumentError, key) { client.search_unified(playable_key: key) }
    end
    assert_raises(ArgumentError) { client.search_unified }
    assert_raises(ArgumentError) { client.search_unified(code_key: "", playable_key: nil, email: " ") }
    assert_empty @unified.requests
  end

  test "a read-only config may POST to listRecords and nowhere else, and only a config with search fields may search" do
    client = Airtable::Client.new(config: @lookup_config, pacer: @pacer)

    assert_raises(ArgumentError) { client.create_records([ { L[:code_url] => "x" } ]) }
    assert_raises(ArgumentError) { client.send(:send_request, "POST", body: "{}") }
    assert_raises(ArgumentError) { client.send(:send_request, "POST", body: "{}", path: "#{@lookup_config.records_path}/other") }
    assert_raises(ArgumentError) { client.send(:send_request, "POST", body: "{}", path: "#{@lookup_config.records_path}/listRecords/x") }
    assert_raises(ArgumentError) { client.send(:send_request, "PATCH", body: "{}", path: "#{@lookup_config.records_path}/listRecords") }
    assert_raises(ArgumentError) { client.send(:send_request, "DELETE", path: "#{@lookup_config.records_path}/listRecords") }
    assert_raises(ArgumentError) { Airtable::Client.new(config: @config, pacer: @pacer).search_unified(email: "pat@example.com") }
    assert_empty @unified.requests
  end

  test "ImageStore.presigned_get_url signs a one-hour link to the stand-in bucket without a request, and refuses a bad key or expiry" do
    key = ImageStore::Keys.generate(:ship)
    before = @r2.request_count

    url = URI.parse(ImageStore.presigned_get_url(key, expires_in: 3600))

    assert_equal URI.parse(@r2.url).host, url.host
    assert_includes url.path, key
    assert_equal "3600", Rack::Utils.parse_query(url.query)["X-Amz-Expires"]
    assert_equal before, @r2.request_count
    assert_raises(ImageStore::Refused) { ImageStore.presigned_get_url("images/ship/not-ours.png", expires_in: 60) }
    assert_raises(ImageStore::Refused) { ImageStore.presigned_get_url(key, expires_in: 0) }
  end

  test "Hca::Me.identity reads the name, primary email, birthday and primary address, and nothing else; its inspect shows none of it" do
    found = Hca::Me.identity(FakeHca::ACCESS_TOKEN, http: Hca::Http.new(base_url: @hca.url))

    assert_equal [ "Pat", "Example", "pat.example@example.com", Date.new(2010, 5, 4) ], [ found.first_name, found.last_name, found.email, found.birthday ]
    assert_equal [ "Home Example Street", "Unit 9", "Exampleville", "EX", "12345", "US" ],
                 [ found.address.line_1, found.address.line_2, found.address.city, found.address.state, found.address.postal_code, found.address.country ]
    assert_equal "#<Hca::Me::Identity>", found.inspect
    assert_not_includes found.members.map(&:to_s), "phone_number"
  end

  test "Hca::Me.identity: no primary among several addresses, a bad birthday or email are nil; 401 is unauthorized" do
    @hca.me = [ 200, { "identity" => IDENTITY.merge("birthday" => "not a date", "primary_email" => "nope",
                                                  "addresses" => [ FakeHca.address("addr_a"), FakeHca.address("addr_b") ]) } ]
    found = Hca::Me.identity(FakeHca::ACCESS_TOKEN, http: Hca::Http.new(base_url: @hca.url))

    assert_equal [ nil, nil, nil ], [ found.address, found.birthday, found.email ]
    error = assert_raises(Hca::LookupError) { Hca::Me.identity("wrong-token", http: Hca::Http.new(base_url: @hca.url)) }
    assert_equal :unauthorized, error.code
  end
end
