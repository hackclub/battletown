require "test_helper"
require_relative "../../support/unified_airtable_helper"

# An approved ship as the row the Approved Projects table gets, field by field, and what it must never carry.
class UnifiedYsws::RowTest < ActiveSupport::TestCase
  include UnifiedAirtableHelper

  F = UnifiedAirtableHelper::FIELD

  def row(ship, lookup: nil, app_url: APP_URL) = UnifiedYsws::Row.fields(ship, lookup: lookup, config: @config, app_url: app_url)

  def lookup_for(ship, records) = UnifiedYsws::Lookup.new(records, ship: ship, key: UnifiedYsws::CodeUrl.key(ship.repo_url), config: @config)

  test "every field Save Point's rows carry that Battletown holds, from the ship, its project and its user" do
    user = unified_player(email: "octo@example.com")
    HackatimeConnection.create!(user: user, hackatime_uid: "4242", access_token: "token", scopes: "profile read", connected_at: NOW)
    ship = approved_ship(user)

    fields = row(ship)

    assert_equal "https://github.com/octo/space-farm", fields[F[:code_url]]
    assert_equal "https://octo.example.org/space-farm", fields[F[:playable_url]]
    assert_equal "Built the cow physics.", fields[F[:description]]
    assert_equal "octo@example.com", fields[F[:email]]
    assert_equal "octo", fields[F[:github_username]]
    assert_equal [ "rech8dLRbNGPINPAE" ], fields[F[:program]]
    assert_equal "2026-12-02", fields[F[:approved_at]]
    assert_in_delta 4.5, fields[F[:hours]]
    assert_equal <<~TEXT.chomp, fields[F[:hours_justification]]
      [HACKATIME]
      Hackatime ID: 4242
      Hackatime Projects: space-farm 11/20/2026-11/24/2026

      [DEFLATION JUSTIFICATION]
      Deflated from 5 to 4.5 hours by the Battletown reviewer. Battletown's review form records the approved hours, not a reason for the cut.

      [ADDITIONAL JUSTIFICATION]
      Approved in Battletown on 12/2/2026: 4.5 hours of the 5 hours Hackatime counted on this project from 11/20/2026 to 11/24/2026. Each Battletown ship claims only the time since the project's previous ship. Review in Battletown: https://battletown.example.org/admin/ships/#{ship.id}
    TEXT
    assert_not fields.key?(F[:duplicate_justification]), "nothing to justify: no other record of this code URL"
  end

  test "only fields that exist in the table's config are sent, and nothing personal Battletown was not asked to send" do
    user = unified_player(email: "octo@example.com")
    ship = approved_ship(user)

    fields = row(ship)

    assert_empty fields.keys - @config.fields.values, "only mapped, existing fields"
    dump = fields.to_json
    [ "Player Example", "U0SECRETSLACK", user.hca_uid, user.public_slug.to_s ].compact_blank.each { |secret| assert_not_includes dump, secret }
    assert_not_includes fields.keys, @config.read_field(:program_name), "the rollup is read, never written"
  end

  test "rounded to two decimals, and a ship approved at its coded time has no deflation section" do
    ship = approved_ship(coded: 3601 * 3, approved: 3601 * 3)

    fields = row(ship)

    assert_in_delta 3.0, fields[F[:hours]]
    assert_equal 3.0, UnifiedYsws::Row.hours(ship)
    assert_not_includes fields[F[:hours_justification]], "[DEFLATION JUSTIFICATION]"
    assert_includes fields[F[:hours_justification]], "3 hours of the 3 hours"
  end

  test "without Hackatime projects or a connection the section says so; without a demo link or APP_URL those are left out" do
    ship = approved_ship(hackatime: [], demo: nil)

    fields = row(ship, app_url: nil)

    assert_includes fields[F[:hours_justification]], "[HACKATIME]\nHackatime Projects: none recorded, 11/20/2026-11/24/2026"
    assert_not_includes fields[F[:hours_justification]], "Hackatime ID"
    assert_not_includes fields[F[:hours_justification]], "Review in Battletown"
    assert_not fields.key?(F[:playable_url])
    assert_nil UnifiedYsws::Row.review_link(ship, "http://insecure.example.org")
  end

  test "the description is rich text in Airtable: Markdown punctuation is escaped line by line, so it arrives as typed" do
    ship = approved_ship(description: "# Not a heading\n*stars* and [links](x)\r\n1. not a list")

    assert_equal "\\# Not a heading\n\\*stars\\* and \\[links\\](x)\n1\\. not a list", row(ship)[F[:description]]
  end

  test "an email that does not look like one is left out rather than refused by Airtable" do
    user = unified_player
    user.update_column(:email, "not an email")

    assert_not row(approved_ship(user)).key?(F[:email])
  end

  test "the duplicate justification names other programs' records of the same code URL, never the people in them" do
    ship = approved_ship
    records = [
      { "id" => "rec00000000000001", "fields" => { F[:code_url] => "https://github.com/Octo/space-farm.git", F[:program] => [ "recJAMEGAM000000" ],
                                                  @config.read_field(:program_name) => "jame gam", F[:approved_at] => "2026-10-31", F[:hours] => 13.48,
                                                  F[:email] => "someone@example.com" } },
      { "id" => "rec00000000000002", "fields" => { F[:code_url] => "https://github.com/octo/space-farm-two", F[:program] => [ "recOTHER0000000" ],
                                                  @config.read_field(:program_name) => "Other", F[:approved_at] => "2026-10-01", F[:hours] => 2 } }
    ]

    text = row(ship, lookup: lookup_for(ship, records))[F[:duplicate_justification]]

    assert_equal "This code URL is already in the Unified YSWS DB: jame gam (approved 10/31/2026, 13.48 hours). Battletown counts only Hackatime time " \
                 "from 11/20/2026 to 11/24/2026, the dates of this ship, so time those records counted before then is not claimed again.", text
    assert_not_includes text, "someone@example.com"
    assert_not_includes text, "Other", "a longer URL that only contains this one is a different project"
  end

  test "a later ship of the same project says which earlier Battletown ships it follows and claims only its own hours" do
    user = unified_player
    first = approved_ship(user, from: Date.new(2026, 11, 10), to: Date.new(2026, 11, 12), coded: 3 * 3600, approved: 3 * 3600, reviewed_at: NOW - 10.days, queued: false)
    later = approved_ship(user, project: first.project)

    text = row(later)[F[:duplicate_justification]]

    assert_equal "This updates an earlier Battletown ship of this project (approved 11/23/2026, 3 hours from 11/10/2026-11/12/2026). " \
                 "This record claims only the 4.5 hours from 11/20/2026-11/24/2026, which no earlier ship claimed.", text
    assert_nil row(first)[F[:duplicate_justification]], "the first ship follows nothing"
  end

  test "a teammate's Battletown row of the same repo is mentioned without naming them" do
    ship = approved_ship(unified_player(email: "me@example.com"))
    records = [ { "id" => "rec00000000000003", "fields" => { F[:code_url] => ship.repo_url, F[:program] => [ @config.program_record_id ],
                                                            @config.read_field(:program_name) => "Battletown", F[:approved_at] => "2026-11-30",
                                                            F[:hours] => 2, F[:email] => "friend@example.com" } } ]

    text = row(ship, lookup: lookup_for(ship, records))[F[:duplicate_justification]]

    assert_includes text, "for another Battletown player on the same repo (Battletown (approved 11/30/2026, 2 hours))"
    assert_not_includes text, "friend@example.com"
  end

  test "the lookup recognises this ship's own row only by program, email, approval date and hours together" do
    user = unified_player(email: "Me@Example.com")
    ship = approved_ship(user)
    own = { F[:code_url] => ship.repo_url, F[:program] => [ @config.program_record_id ], F[:approved_at] => "2026-12-02", F[:hours] => 4.5, F[:email] => "me@example.com" }

    assert_equal "rec00000000000009", lookup_for(ship, [ { "id" => "rec00000000000009", "fields" => own } ]).own_record_id
    [ { F[:hours] => 4 }, { F[:approved_at] => "2026-12-01" }, { F[:email] => "other@example.com" }, { F[:program] => [ "recOTHER0000000" ] },
      { F[:code_url] => "https://github.com/octo/other" } ].each do |change|
      assert_nil lookup_for(ship, [ { "id" => "rec00000000000009", "fields" => own.merge(change) } ]).own_record_id, change.inspect
    end
  end

  test "code URLs are compared the way Save Point compares them" do
    assert_equal "github.com/octo/space-farm", UnifiedYsws::CodeUrl.key("https://www.GitHub.com/Octo/space-farm.git/tree/main?x=1#y")
    assert_equal "github.com/octo/space-farm", UnifiedYsws::CodeUrl.key("github.com/octo/space-farm/")
    assert_nil UnifiedYsws::CodeUrl.key("https://x.io"), "too short to search for"
    assert_nil UnifiedYsws::CodeUrl.key(%(https://example.org/a"b)), "never anything that could end the formula's string"
    assert_equal "octo", UnifiedYsws::CodeUrl.github_username("https://github.com/octo/space-farm")
    assert_nil UnifiedYsws::CodeUrl.github_username("https://gitlab.com/octo/space-farm")
  end
end
