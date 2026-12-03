require "test_helper"
require_relative "../../support/unified_airtable_helper"

# The `unified_submissions:` and `unified_lookup:` parts of config/airtable.yml, the two reads the push makes with them, and the Hack Club Auth
# identity reader.
class Airtable::UnifiedConfigsTest < ActiveSupport::TestCase
  include UnifiedAirtableHelper

  F = UnifiedAirtableHelper::FIELD
  L = UnifiedAirtableHelper::LOOKUP

  def raw = YAML.safe_load_file(Rails.root.join("config/airtable.yml"), aliases: true).dig("shared", "unified_submissions").deep_symbolize_keys

  test "the shipped submission config is blank until the owner makes the base, and says which ids are missing" do
    config = Airtable::SubmissionConfig.current

    assert_not config.configured?
    assert_equal [ "base_id", "table_id", *Airtable::SubmissionConfig::LOGICAL_FIELDS.map(&:to_s) ], config.blanks
    assert_equal false, config.allow_incomplete
    assert_equal 3600, config.screenshot_url_ttl
    assert_equal [ 24, 14 ], [ config.awaiting_signin_retry_hours, config.awaiting_signin_max_days ]
    assert @config.configured?, "the test's made-up ids fill every blank"
    assert_raises(ArgumentError) { Airtable::Client.new(config: config) }
  end

  test "every field has its exact name for the setup spec, and a filled-in id that does not look like one fails at load" do
    assert_equal Airtable::SubmissionConfig::LOGICAL_FIELDS.sort, Airtable::SubmissionConfig::FIELD_NAMES.keys.sort
    assert_equal "Battletown Ship ID", Airtable::SubmissionConfig::FIELD_NAMES[:ship_id]
    assert_equal "Automation - Submit to Unified YSWS", Airtable::SubmissionConfig::FIELD_NAMES[:submit_to_unified]
    assert_raises(ArgumentError) { Airtable::SubmissionConfig.from_hash(raw.merge(base_id: "Battletown")) }
    assert_raises(ArgumentError) { Airtable::SubmissionConfig.from_hash(raw.merge(fields: raw[:fields].merge(email: "Email"))) }
    assert_raises(ArgumentError) { Airtable::SubmissionConfig.from_hash(raw.merge(fields: raw[:fields].except(:ship_id))) }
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

  test "find_by_code_url refuses a key that could break the formula" do
    client = Airtable::Client.new(config: @lookup_config, pacer: @pacer)

    [ %(github.com/a"b/c), "github.com/a}b/c", "short" ].each { |key| assert_raises(ArgumentError, key) { client.find_by_code_url(key) } }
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
