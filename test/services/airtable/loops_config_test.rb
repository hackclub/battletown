require "test_helper"

class Airtable::LoopsConfigTest < ActiveSupport::TestCase
  RAW = Rails.application.config_for(:airtable).fetch(:loops_users)

  test "the committed config points at Battletown's base and its Users table" do
    config = Airtable::LoopsConfig.current

    assert_equal [ "appLrhe5U9KVflXZJ", "tbl6bqzTHBkHzcCIB" ], [ config.base_id, config.table_id ]
    assert_equal config.blanks.empty?, config.configured?
  end

  test "it is configured only when the base, the table and all its fields are set, and a field id that does not look like one fails at load" do
    ids = Airtable::LoopsConfig::LOGICAL_FIELDS.each_with_index.to_h { |name, index| [ name, "fld#{format('%014d', index + 1)}" ] }
    full = Airtable::LoopsConfig.from_hash(RAW.merge(fields: ids))

    assert full.configured?
    assert_not full.with(fields: ids.except(:last_signed_in_at)).configured?
    assert_equal [ "last_signed_in_at" ], full.with(fields: ids.except(:last_signed_in_at)).blanks
    assert_raises(ArgumentError) { Airtable::LoopsConfig.from_hash(RAW.merge(fields: ids.merge(email: "Email"))) }
    assert_raises(ArgumentError) { Airtable::LoopsConfig.from_hash(RAW.merge(batch_size: 11)) }
    assert_raises(ArgumentError) { Airtable::LoopsConfig.from_hash(RAW.merge(min_interval_seconds: 0.1)) }
  end

  test "the column names are the ones email-tools reads: Email, and Loops - properties in lowerCamelCase prefixed with the program" do
    names = Airtable::LoopsConfig::FIELD_NAMES

    assert_equal Airtable::LoopsConfig::LOGICAL_FIELDS.sort, names.keys.sort
    assert_equal "Email", names[:email]
    names.except(:email, :first_name, :last_name).each_value { |name| assert_match(/\ALoops - (Override - )?battletown[A-Z][A-Za-z]+\z/, name) }
  end

  test "the client only syncs with this config, only its Loops fields, only one email at a time, and nothing else is possible with it" do
    ids = Airtable::LoopsConfig::LOGICAL_FIELDS.each_with_index.to_h { |name, index| [ name, "fld#{format('%014d', index + 1)}" ] }
    config = Airtable::LoopsConfig.from_hash(RAW.merge(fields: ids))
    client = Airtable::Client.new(config: config, token: "patX.test")
    row = { ids[:email] => "a@example.com" }

    assert_raises(ArgumentError) { client.create_records([ row ]) } # a create would be refused: there is no create for this table
    assert_raises(ArgumentError) { client.sync_contacts([]) }
    assert_raises(ArgumentError) { client.sync_contacts([ { ids[:first_name] => "No Email" } ]) }
    assert_raises(ArgumentError) { client.sync_contacts([ row.merge("fldNOTOURFIELD0000" => "x") ]) }
    assert_raises(ArgumentError) { client.sync_contacts([ row, { ids[:email] => "A@example.com" } ]) }
    assert_raises(ArgumentError) { client.sync_contacts(Array.new(11) { |i| { ids[:email] => "p#{i}@example.com" } }) }
    assert_raises(ArgumentError) { Airtable::Client.new(config: config.with(fields: ids.except(:email)), token: "patX.test").sync_contacts([ row ]) }
    assert_raises(ArgumentError) { Airtable::Client.new(config: Airtable::Config.current, token: "patX.test").sync_contacts([ row ]) }
    assert_raises(ArgumentError) { client.find_by_field_value(:email, "a-example") }
  end
end
