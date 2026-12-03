require "test_helper"
require_relative "../../support/unified_airtable_helper"

# The `unified:` part of config/airtable.yml and the read-only lookup the push makes with it.
class Airtable::UnifiedConfigTest < ActiveSupport::TestCase
  include UnifiedAirtableHelper

  F = UnifiedAirtableHelper::FIELD

  def raw = YAML.safe_load_file(Rails.root.join("config/airtable.yml"), aliases: true).dig("shared", "unified").deep_symbolize_keys

  def client = Airtable::Client.new(config: @config, pacer: @pacer)

  test "the shipped config: the Unified base, the Approved Projects table, the Battletown program record, field ids only, no gaps" do
    config = Airtable::UnifiedConfig.current

    assert_equal [ "app3A5kJwYqxMLOgh", "tblzWWGUYHVH7Zyqf", "rech8dLRbNGPINPAE" ], [ config.base_id, config.table_id, config.program_record_id ]
    assert_equal Airtable::Config.current.base_id, config.base_id, "the same base as the NPS rows"
    assert_equal Airtable::UnifiedConfig::LOGICAL_FIELDS.sort, config.fields.keys.sort
    assert(config.fields.values.all? { |id| id.match?(/\Afld[A-Za-z0-9]{14}\z/) })
    assert_empty config.gaps
    assert_equal 1, config.batch_size
    assert_not config.marker?
    assert_equal "/v0/app3A5kJwYqxMLOgh/tblzWWGUYHVH7Zyqf", config.records_path
  end

  test "a typo fails at load: an unknown name, a name instead of an id, a bad base, a formula-breaking field name, too fast a pace" do
    assert_raises(ArgumentError) { Airtable::UnifiedConfig.from_hash(raw.merge(fields: raw[:fields].merge(first_name: "fldAAAAAAAAAAAAAA"))) }
    assert_raises(ArgumentError) { Airtable::UnifiedConfig.from_hash(raw.merge(fields: raw[:fields].merge(email: "Email"))) }
    assert_raises(ArgumentError) { Airtable::UnifiedConfig.from_hash(raw.merge(base_id: "Unified")) }
    assert_raises(ArgumentError) { Airtable::UnifiedConfig.from_hash(raw.merge(code_url_field_name: %(Code"} URL))) }
    assert_raises(ArgumentError) { Airtable::UnifiedConfig.from_hash(raw.merge(min_interval_seconds: 0.1)) }
    assert_raises(ArgumentError) { Airtable::UnifiedConfig.from_hash(raw.merge(batch_size: 2)) }
  end

  test "an unmapped content field is a gap, never fixed by sending it elsewhere" do
    config = Airtable::UnifiedConfig.from_hash(raw.merge(fields: raw[:fields].merge(playable_url: nil)))

    assert_equal [ :playable_url ], config.gaps
    assert_not UnifiedYsws::Row.fields(approved_ship(queued: false), config: config).key?(nil)
  end

  test "find_by_code_url is a GET with the code URL in a FIND formula, reads only the asked fields, and keeps only valid record ids" do
    @fake.seed(F[:code_url] => "https://github.com/octo/space-farm", F[:email] => "a@example.com", F[:hours] => 2, "fldSOMETHINGELSE1" => "not asked")

    records = client.find_by_code_url("github.com/octo/space-farm")

    assert_equal 1, records.size
    assert_match Airtable::Client::RECORD_ID, records.first["id"]
    assert_not records.first["fields"].key?("fldSOMETHINGELSE1")
    assert_equal "GET", @fake.requests.sole.verb
  end

  test "find_by_code_url refuses a key that could break the formula, and the NPS marker lookup refuses this config" do
    [ %(github.com/a"b/c), "github.com/a}b/c", "short", "GITHUB.COM/A/B" ].each do |key|
      assert_raises(ArgumentError, key) { client.find_by_code_url(key) }
    end
    assert_raises(ArgumentError) { client.find_by_marker("bt-nps-abc") }
    assert_raises(ArgumentError) { Airtable::Client.new(config: Airtable::Config.current.with(base_url: @fake.url), pacer: @pacer).find_by_code_url("github.com/octo/space-farm") }
    assert_empty @fake.requests
  end
end
