require "test_helper"

# The base is shared and not ours to change: the only thing Battletown may send to Airtable is a new row (an NPS answer, an approved ship) and
# read-only lookups. This fails the day anything in app/ or lib/ learns another way to write, however it is spelled.
class Airtable::CreateOnlyTest < ActiveSupport::TestCase
  ROOTS = %w[app lib config].freeze
  # Ways to change or remove something over HTTP, or to say "upsert" to Airtable.
  FORBIDDEN = /Net::HTTP::(Patch|Put|Delete|Options|Head|Propfind|Copy|Move)\b|performUpsert|[Uu]psert|["':]\s*(PATCH|PUT|DELETE)\b|\b(http|client|request|conn|connection|faraday)\.(patch|put|delete)\b|send_request\(\s*["'](?!GET|POST)|\/v0\/meta|\/meta\/bases|createField|updateField|createTable|updateTable/
  AIRTABLE_FILE = /airtable/i

  def code_files
    ROOTS.flat_map { |root| Dir[Rails.root.join(root, "**/*.{rb,rake,yml,erb}")] }
  end

  # Comments are where the rule is explained ("no update, upsert, delete"): only code counts.
  def code_of(path)
    File.read(path).lines.reject { |line| line.strip.start_with?("#") }.map { |line| line.sub(/\s#(?!\{).*\z/, "") }.join
  end

  test "nothing that talks about Airtable can patch, put, delete, upsert or touch the schema" do
    airtable_files = code_files.select { |path| File.read(path).match?(AIRTABLE_FILE) || path.include?("airtable") }
    assert_includes airtable_files.map { |path| File.basename(path) }, "client.rb", "the guard did not find the Airtable client"

    offenders = airtable_files.reject { |path| path == __FILE__ }.select { |path| code_of(path).match?(FORBIDDEN) }
    assert_empty offenders.map { |path| path.delete_prefix("#{Rails.root}/") }
  end

  test "the Airtable host and its API paths are named in the config and nowhere else in the app" do
    mentions = code_files.reject { |path| path == __FILE__ || path.end_with?("config/environments/production.rb") }
                         .select { |path| code_of(path).match?(%r{api\.airtable\.com|/v0/}) }
    assert_equal [ "app/services/airtable/config.rb" ], mentions.map { |path| path.delete_prefix("#{Rails.root}/") }
  end

  test "Net::HTTP is not used for Airtable anywhere but the client, and the client has two verbs" do
    users = code_files.select { |path| code_of(path).match?(/Net::HTTP/) && File.read(path).match?(AIRTABLE_FILE) }
    assert_equal [ "app/services/airtable/client.rb" ], users.map { |path| path.delete_prefix("#{Rails.root}/") }
    assert_equal %w[GET POST], Airtable::Client::VERBS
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
    assert_raises(ArgumentError) { Airtable::SubmissionConfig.from_hash(submissions.deep_symbolize_keys.merge(fields: submissions["fields"].merge("brand_new" => "")).deep_symbolize_keys) }
    assert_equal Airtable::UnifiedLookupConfig::LOGICAL_FIELDS.map(&:to_s).sort, lookup["fields"].keys.sort
    assert Airtable::UnifiedLookupConfig.current.read_only?
    assert_not_equal Airtable::UnifiedLookupConfig.current.base_id, Airtable::SubmissionConfig.current.base_id
  end
end
