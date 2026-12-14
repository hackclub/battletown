require "test_helper"

# The base is shared and not ours to change: the only things Battletown may send to Airtable are a new row (an NPS entry, an approved ship),
# read-only lookups, an update of the NPS row it created for a person's day (Airtable::Client#update_records: PATCH, the NPS table's
# records path, the answer's fields only), and the Loops users sync (Airtable::Client#sync_contacts: the one upsert, PATCH to the Loops users table of
# Battletown's own base, rows matched on Email, the Loops fields only). This fails the day anything in app/ or lib/ learns another way to write,
# however it is spelled.
class Airtable::CreateOnlyTest < ActiveSupport::TestCase
  ROOTS = %w[app lib config].freeze
  CLIENT = "app/services/airtable/client.rb".freeze
  # Ways to change or remove something over HTTP, or to say "upsert" to Airtable.
  FORBIDDEN = /Net::HTTP::(Patch|Put|Delete|Options|Head|Propfind|Copy|Move)\b|performUpsert|[Uu]psert|["':]\s*(PATCH|PUT|DELETE)\b|\b(http|client|request|conn|connection|faraday)\.(patch|put|delete)\b|send_request\(\s*["'](?!GET|POST)|\/v0\/meta|\/meta\/bases|createField|updateField|createTable|updateTable/
  # The whole of the exceptions, in the client and nowhere else: the verb named once (UPDATE = "PATCH"), its request class once, and the upsert
  # keyword once (the Loops users sync).
  CLIENT_ALLOWED = [ '"PATCH', "performUpsert", "Net::HTTP::Patch" ].freeze # in the order they appear in the client
  AIRTABLE_FILE = /airtable/i

  def code_files
    ROOTS.flat_map { |root| Dir[Rails.root.join(root, "**/*.{rb,rake,yml,erb}")] }
  end

  # Comments are where the rule is explained ("no update, upsert, delete"): only code counts.
  def code_of(path)
    File.read(path).lines.reject { |line| line.strip.start_with?("#") }.map { |line| line.sub(/\s#(?!\{).*\z/, "") }.join
  end

  def forbidden_in(path) = code_of(path).to_enum(:scan, FORBIDDEN).map { Regexp.last_match[0] }

  test "nothing that talks about Airtable can put, delete, upsert or touch the schema, and only the client can patch, in exactly one place" do
    airtable_files = code_files.select { |path| File.read(path).match?(AIRTABLE_FILE) || path.include?("airtable") }
    assert_includes airtable_files.map { |path| File.basename(path) }, "client.rb", "the guard did not find the Airtable client"

    offenders = airtable_files.reject { |path| path == __FILE__ || path.end_with?(CLIENT) }.select { |path| forbidden_in(path).any? }
    assert_empty offenders.map { |path| path.delete_prefix("#{Rails.root}/") }
    assert_equal CLIENT_ALLOWED, forbidden_in(Rails.root.join(CLIENT).to_s), "the client may name PATCH once, the upsert keyword once and its request class once, and nothing else"
  end

  test "the guard still catches every other way to write, in the client too" do
    [ 'send_request("PUT")', 'send_request("DELETE")', "Net::HTTP::Put.new(path)", "Net::HTTP::Delete.new(path)", 'verb = "DELETE"', "http.delete(path)",
      'body = { "performUpsert" => {} }', "client.upsert(rows)", "/v0/meta/bases/app/tables", "createField", "updateTable", 'send_request("PATCH")',
      "Net::HTTP::Patch.new(other)", "request.patch(path)" ].each do |line|
      assert_match FORBIDDEN, line
    end
    assert_no_match FORBIDDEN, "send_request(UPDATE, body: body)"
  end

  test "the Airtable host and its API paths are named in the config and nowhere else in the app" do
    mentions = code_files.reject { |path| path == __FILE__ || path.end_with?("config/environments/production.rb") }
                         .select { |path| code_of(path).match?(%r{api\.airtable\.com|/v0/}) }
    assert_equal [ "app/services/airtable/config.rb" ], mentions.map { |path| path.delete_prefix("#{Rails.root}/") }
  end

  test "Net::HTTP is not used for Airtable anywhere but the client, and the client has three verbs, PATCH only for update_records and sync_contacts" do
    users = code_files.select { |path| code_of(path).match?(/Net::HTTP/) && File.read(path).match?(AIRTABLE_FILE) }
    assert_equal [ CLIENT ], users.map { |path| path.delete_prefix("#{Rails.root}/") }
    assert_equal %w[GET POST PATCH], Airtable::Client::VERBS
    assert_equal "PATCH", Airtable::Client::UPDATE
    assert_equal %i[score doing_well improve answered_at], Airtable::Client::UPDATE_FIELDS
    callers = code_files.select { |path| code_of(path).match?(/send_request\(\s*UPDATE\b|\bUPDATE\s*=>/) }
    assert_equal [ CLIENT ], callers.map { |path| path.delete_prefix("#{Rails.root}/") }
    assert_equal 2, code_of(Rails.root.join(CLIENT).to_s).scan(/send_request\(\s*UPDATE\b/).size, "two callers of the update verb: update_records and sync_contacts"
    users_of_update = code_files.reject { |path| path.include?("/test/") }.select { |path| code_of(path).match?(/\.update_records\b/) }
    assert_equal [ "app/services/nps/airtable_push.rb" ], users_of_update.map { |path| path.delete_prefix("#{Rails.root}/") }
    users_of_sync = code_files.reject { |path| path.include?("/test/") }.select { |path| code_of(path).match?(/\.sync_contacts\b/) }
    assert_equal [ "app/services/loops/user_sync.rb" ], users_of_sync.map { |path| path.delete_prefix("#{Rails.root}/") }
  end

  test "the one read-only POST: search_unified sends a formula to the Unified table's listRecords path, from one place, and nothing else may POST there" do
    client = code_of(Rails.root.join(CLIENT).to_s)

    assert_equal "listRecords", Airtable::Client::LIST_RECORDS
    assert_equal 2, client.scan(/send_request\(\s*"POST"/).size, "two POSTs in the client: create_records and the search"
    assert_equal 1, client.scan(/send_request\("POST", body: JSON\.generate\(body\), path: "\#\{@config\.records_path\}\/\#\{LIST_RECORDS\}"\)/).size, "one search request, to the table's listRecords path"
    assert_includes client, 'verb != "GET" && read_only? && !(verb == "POST" && path == search_path)'
    users = code_files.reject { |path| path.include?("/test/") }.select { |path| code_of(path).match?(/\.search_unified\b/) }
    assert_equal [ "app/services/unified_ysws/double_claim.rb" ], users.map { |path| path.delete_prefix("#{Rails.root}/") }
    # Still true with the new request: nothing in app/ can PUT, DELETE, PATCH or upsert, however it is spelled.
    assert_match FORBIDDEN, 'send_request("PATCH", path: "/listRecords")'
    assert_match FORBIDDEN, "Net::HTTP::Delete.new(path)"
  end

  test "the Loops users config can name nothing but the Loops fields, and only the sync's own table is ever upserted" do
    yaml = YAML.safe_load_file(Rails.root.join("config/airtable.yml"), aliases: true)["shared"]["loops_users"]

    assert_equal Airtable::LoopsConfig::LOGICAL_FIELDS.map(&:to_s).sort, yaml["fields"].keys.sort
    assert(yaml["fields"].values.all? { |id| id.to_s.empty? || id.match?(/\Afld[A-Za-z0-9]{14}\z/) })
    assert_raises(ArgumentError) { Airtable::LoopsConfig.from_hash(yaml.deep_symbolize_keys.merge(fields: yaml["fields"].merge("brand_new" => "").deep_symbolize_keys)) }
    assert_not_equal Airtable::Config.current.base_id, Airtable::LoopsConfig.current.base_id, "the Loops sync never writes to the shared Unified YSWS base"
  end

  test "the config maps only existing field ids and has no way to name a new field" do
    raw = YAML.safe_load_file(Rails.root.join("config/airtable.yml"), aliases: true).dig("shared", "nps")

    assert_equal Airtable::Config::LOGICAL_FIELDS.map(&:to_s).sort, raw["fields"].keys.sort
    assert(raw["fields"].values.all? { |id| id.match?(/\Afld[A-Za-z0-9]{14}\z/) })
    assert_raises(ArgumentError) { Airtable::Config.from_hash(raw.deep_symbolize_keys.merge(fields: { brand_new: "fldAAAAAAAAAAAAAA" })) }
  end

  test "the approved-ships configs: the submission base has every field named (blank until the base exists), the Unified lookup is read only" do
    yaml = YAML.safe_load_file(Rails.root.join("config/airtable.yml"), aliases: true)["shared"]
    submissions = yaml["unified_submissions"]
    lookup = yaml["unified_lookup"]

    assert_equal Airtable::SubmissionConfig::LOGICAL_FIELDS.map(&:to_s).sort, submissions["fields"].keys.sort
    assert(submissions["fields"].values.all? { |id| id.to_s.empty? || id.match?(/\Afld[A-Za-z0-9]{14}\z/) })
    assert_equal false, submissions["allow_incomplete"], "incomplete rows are never sent unless the owner says so"
    assert_equal true, submissions["tick_submit"], "a complete row is created ticked, so the base's automation copies it at once (the owner turned this on 2026-12-14)"
    assert_raises(ArgumentError) { Airtable::SubmissionConfig.from_hash(submissions.deep_symbolize_keys.merge(fields: submissions["fields"].merge("brand_new" => "")).deep_symbolize_keys) }
    assert_equal Airtable::UnifiedLookupConfig::LOGICAL_FIELDS.map(&:to_s).sort, lookup["fields"].keys.sort
    assert Airtable::UnifiedLookupConfig.current.read_only?
    assert_not_equal Airtable::UnifiedLookupConfig.current.base_id, Airtable::SubmissionConfig.current.base_id
  end
end
