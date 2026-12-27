require "test_helper"
require_relative "../../support/unified_airtable_helper"

# An approved ship as the row of Battletown's YSWS submission table, field by field (Save Point's field set), and what it must never carry.
class UnifiedYsws::RowTest < ActiveSupport::TestCase
  include UnifiedAirtableHelper

  F = UnifiedAirtableHelper::FIELD
  L = UnifiedAirtableHelper::LOOKUP
  URL = "https://r2.example.invalid/signed?X-Amz-Signature=abc".freeze

  def row(ship, who: identity, url: URL, lookup: nil, config: @config)
    UnifiedYsws::Row.fields(ship, identity: who, screenshot_url: url, lookup: lookup, config: config)
  end

  def lookup_for(ship, records, email: "pat.example@example.com")
    UnifiedYsws::Lookup.new(records, ship: ship, key: UnifiedYsws::CodeUrl.key(ship.repo_url), email: email, config: @lookup_config)
  end

  test "the reviewer's technical features go to their field when the config maps it, and nowhere when it does not" do
    ship = approved_ship(unified_player)
    ship.update_columns(technical_features: "Custom physics engine in 400 lines of Rust.")
    unmapped = @config.with(fields: UnifiedAirtableHelper::SUBMISSION_FIELDS.except(:justification_technical))

    assert_equal "Custom physics engine in 400 lines of Rust.", row(ship)[F[:justification_technical]]
    assert_not row(ship, config: unmapped).values.include?("Custom physics engine in 400 lines of Rust."), "unmapped: not sent"
    assert unmapped.configured?, "an unmapped optional field never stops the push"
  end

  test "every field of Save Point's row, from the ship and from Hack Club Auth, and the box ticked because it is complete" do
    user = unified_player
    HackatimeConnection.create!(user: user, hackatime_uid: "4242", access_token: "token", scopes: "profile read", connected_at: NOW)
    ship = approved_ship(user)

    fields = row(ship)

    assert_equal "ship-#{ship.id}", fields[F[:ship_id]]
    assert_equal "https://github.com/octo/space-farm", fields[F[:code_url]]
    assert_equal "https://octo.example.org/space-farm", fields[F[:playable_url]]
    assert_equal [ "Pat", "Example", "pat.example@example.com" ], fields.values_at(F[:first_name], F[:last_name], F[:email])
    assert_equal [ { "url" => URL } ], fields[F[:screenshot]]
    assert_equal "Built the cow physics.", fields[F[:description]]
    assert_equal [ "Home Example Street", "Unit 9", "Exampleville", "EX", "US", "12345" ],
                 fields.values_at(F[:address_line_1], F[:address_line_2], F[:city], F[:state], F[:country], F[:zip])
    assert_equal "2010-05-04", fields[F[:birthday]]
    assert_in_delta 4.5, fields[F[:hours]]
    assert_equal "space-farm 11/20/2026-11/24/2026", fields[F[:justification_hackatime]]
    assert_equal "4242", fields[F[:justification_hackatime_id]]
    assert_equal "Deflated from 5 hours to 4.5 hours. No reason was recorded when it was approved.", fields[F[:justification_deflation]]
    assert_equal "Reviewed in Battletown by Veteran on 12/2/2026. Approved 4.5 hours of the 5 hours of Hackatime time coded on this project from " \
                 "11/20/2026 to 11/24/2026. Each Battletown ship counts only the time since the project's previous ship.",
                 fields[F[:justification_additional]]
    assert_equal true, fields[F[:submit_to_unified]]
    assert_not fields.key?(F[:duplicate_justification]), "nothing to justify"
  end

  test "with tick_submit off a complete row still carries the box, as an explicit false" do
    ship = approved_ship(unified_player)
    unticked = @config.with(tick_submit: false)

    assert_empty UnifiedYsws::Row.missing(ship, identity, URL)
    assert row(ship, config: unticked).key?(F[:submit_to_unified]), "present, not missing"
    assert_equal false, row(ship, config: unticked)[F[:submit_to_unified]]
    assert_equal true, row(ship)[F[:submit_to_unified]]
  end

  test "with no Ship ID column the key ends Additional Justification as a reference sentence; with the column, it does not" do
    ship = approved_ship(unified_player)
    unmapped = @config.with(fields: UnifiedAirtableHelper::SUBMISSION_FIELDS.except(:ship_id))

    fields = row(ship, config: unmapped)
    assert_equal "ship-#{ship.id}-bt", UnifiedYsws::Row.marker(ship)
    assert_not fields.key?(F[:ship_id])
    assert fields[F[:justification_additional]].end_with?("Battletown reference: ship-#{ship.id}-bt.")
    assert_includes fields[F[:justification_additional]], "\n\nBattletown reference: ship-"
    assert_not_includes row(ship)[F[:justification_additional]], "Battletown reference"
    assert_equal "ship-#{ship.id}", row(ship)[F[:ship_id]]
    assert_equal "Battletown reference: ship-5-bt.", UnifiedYsws::Row.with_reference(nil, Struct.new(:id).new(5), unmapped)
  end

  test "never sent: the GitHub username (not the repo owner), the phone number, the Slack id, the display name, the account email" do
    user = unified_player(email: "account-only@example.com")
    ship = approved_ship(user)

    fields = row(ship)

    assert_not fields.key?(F[:github_username]), "Hack Club Auth has no GitHub username, and the repo owner (octo) may be somebody else"
    dump = fields.to_json
    [ "+15555550199", "U0SECRETSLACK", "U0EXAMPLE", "Player Example", "account-only@example.com", user.hca_uid, "octo\"" ].each { |secret| assert_not_includes dump, secret }
    assert_empty fields.keys - @config.fields.values, "only mapped fields"
  end

  test "an incomplete row is never ticked: each missing piece is named" do
    ship = approved_ship(demo: nil)

    assert_equal %w[no_screenshot no_playable_url no_email missing_name missing_birthday missing_address],
                 UnifiedYsws::Row.missing(ship, identity(email: nil, first_name: nil, birthday: nil, address: nil), nil)
    assert_equal false, row(ship)[F[:submit_to_unified]]
    assert_empty UnifiedYsws::Row.missing(approved_ship, identity, URL)
  end

  test "rounded to two decimals; a ship approved at its coded time has no deflation" do
    ship = approved_ship(coded: 3601 * 3, approved: 3601 * 3)

    fields = row(ship)

    assert_in_delta 3.0, fields[F[:hours]]
    assert_not fields.key?(F[:justification_deflation])
  end

  test "without Hackatime projects or a connection those are left out" do
    ship = approved_ship(hackatime: [])

    fields = row(ship)

    assert_not fields.key?(F[:justification_hackatime])
    assert_not fields.key?(F[:justification_hackatime_id])
  end

  test "the description is rich text: Markdown punctuation is escaped line by line" do
    ship = approved_ship(description: "# Not a heading\n*stars* and [links](x)\r\n1. not a list")

    assert_equal "\\# Not a heading\n\\*stars\\* and \\[links\\](x)\n1\\. not a list", row(ship)[F[:description]]
  end

  test "the duplicate justification names other programs' records of the same code URL, never the people in them" do
    ship = approved_ship
    records = [
      { "id" => "rec00000000000001", "fields" => { L[:code_url] => "https://github.com/Octo/space-farm.git", L[:program] => [ "recJAMEGAM000000" ],
                                                  L[:program_name] => "jame gam", L[:approved_at] => "2026-10-31", L[:hours] => 13.48, L[:email] => "someone@example.com" } },
      { "id" => "rec00000000000002", "fields" => { L[:code_url] => "https://github.com/octo/space-farm-two", L[:program] => [ "recOTHER0000000" ],
                                                  L[:program_name] => "Other", L[:approved_at] => "2026-10-01", L[:hours] => 2 } }
    ]

    text = row(ship, lookup: lookup_for(ship, records))[F[:duplicate_justification]]

    assert_equal "This code URL is already in the Unified YSWS DB: jame gam (approved 10/31/2026, 13.48 hours). Battletown counts only Hackatime time " \
                 "from 11/20/2026 to 11/24/2026, the dates of this ship, so time those records counted before then is not claimed again.", text
    assert_not_includes text, "someone@example.com"
    assert_not_includes text, "Other", "a longer URL that only contains this one is a different project"
  end

  test "a later ship of the same project says which earlier Battletown ships it follows" do
    user = unified_player
    first = approved_ship(user, from: Date.new(2026, 11, 10), to: Date.new(2026, 11, 12), coded: 3 * 3600, approved: 3 * 3600, reviewed_at: NOW - 10.days, queued: false)
    later = approved_ship(user, project: first.project)

    assert_equal "This updates an earlier Battletown ship of this project (approved 11/23/2026, 3 hours from 11/10/2026-11/12/2026). " \
                 "This record claims only the 4.5 hours from 11/20/2026-11/24/2026, which no earlier ship claimed.", row(later)[F[:duplicate_justification]]
  end

  test "a teammate's Battletown row of the same repo is mentioned without naming them; the same person's is not a teammate" do
    ship = approved_ship
    records = [ { "id" => "rec00000000000003", "fields" => { L[:code_url] => ship.repo_url, L[:program] => [ @lookup_config.program_record_id ], L[:program_name] => "Battletown",
                                                            L[:approved_at] => "2026-11-30", L[:hours] => 2, L[:email] => "friend@example.com" } } ]

    text = row(ship, lookup: lookup_for(ship, records))[F[:duplicate_justification]]

    assert_includes text, "for another Battletown player on the same repo (Battletown (approved 11/30/2026, 2 hours))"
    assert_not_includes text, "friend@example.com"
    assert_empty lookup_for(ship, records, email: "Friend@Example.com").teammates
  end

  test "code URLs are compared the way Save Point compares them" do
    assert_equal "github.com/octo/space-farm", UnifiedYsws::CodeUrl.key("https://www.GitHub.com/Octo/space-farm.git/tree/main?x=1#y")
    assert_nil UnifiedYsws::CodeUrl.key("https://x.io"), "too short to search for"
    assert_nil UnifiedYsws::CodeUrl.key(%(https://example.org/a"b)), "never anything that could end the formula's string"
  end

  test "outside GitHub the whole path is the key, so different repos in one GitLab group or subgroup are never the same code" do
    one = UnifiedYsws::CodeUrl.key("https://gitlab.com/group/sub/space-farm")
    two = UnifiedYsws::CodeUrl.key("https://gitlab.com/group/sub/space-barn")
    other_group = UnifiedYsws::CodeUrl.key("https://gitlab.com/group/other/space-farm")
    assert_equal "gitlab.com/group/sub/space-farm", one
    assert_equal 3, [ one, two, other_group ].uniq.size
    assert_equal one, UnifiedYsws::CodeUrl.key("https://www.GitLab.com/Group/Sub/Space-Farm.git/")
    assert_equal one, UnifiedYsws::CodeUrl.key("https://gitlab.com/group/sub/space-farm/-/tree/main")
    assert_equal "codeberg.org/octo/space-farm", UnifiedYsws::CodeUrl.key("https://codeberg.org/octo/space-farm")
  end

  test "a sourcehut ~user path is a valid key, and GitHub still trims to owner and repo" do
    assert_equal "git.sr.ht/~octo/space-farm", UnifiedYsws::CodeUrl.key("https://git.sr.ht/~octo/space-farm")
    assert_not_equal UnifiedYsws::CodeUrl.key("https://git.sr.ht/~octo/space-farm"), UnifiedYsws::CodeUrl.key("https://git.sr.ht/~other/space-farm")
    assert_match Airtable::Client::CODE_KEY, "git.sr.ht/~octo/space-farm"
    assert_equal "github.com/octo/space-farm", UnifiedYsws::CodeUrl.key("https://github.com/octo/space-farm/tree/main/src")
  end

  # The reviewer's screen as it was at approval (Ships::ReviewCarry.facts), the way the review page saves it.
  def review_facts(ship, checks: {}, **inputs)
    ship.review_draft = { "answers" => {}, "inputs" => inputs.stringify_keys.merge("checks" => checks) }
    ship.update_columns(review_record: Ships::ReviewCarry.record(ship))
  end

  test "a cut carries the reviewer's reason, and the hours it went from and to" do
    ship = approved_ship(coded: 7 * 3600, approved: 4 * 3600)
    ship.update_columns(approved_hours_reason: "Only 3 commits with code changes were made.")

    assert_equal "Deflated from 7 hours to 4 hours. Reason: Only 3 commits with code changes were made.", row(ship)[F[:justification_deflation]]
  end

  test "an old cut with no stored reason falls back to the limits' own sentence, and never to the review form" do
    ship = approved_ship(coded: 5 * 3600, approved: 4 * 3600)
    ship.update_columns(ai_coding_seconds: 3 * 3600 / 2)

    text = row(ship)[F[:justification_deflation]]
    assert_includes text, "Hackatime has 1.5 h of AI coding on this project, which counts at a third"
    assert_not_includes text, "review form"
  end

  test "the additional justification is three paragraphs: the review, the figures, the reference; first name only, no checks list, no link" do
    ship = approved_ship(coded: 4 * 3600, approved: 4 * 3600)
    ship.update_columns(ai_coding_seconds: 3600, art_seconds: 1800)
    ship.reviewer.update_columns(first_name: "Armand", display_name: "Armand Packham-McGuiness")
    review_facts(ship, checks: { "name" => "yes", "readme" => "yes", "demo" => "yes" }, commits: 14, repo: "public", originality: "clear")
    unmapped = @config.with(fields: UnifiedAirtableHelper::SUBMISSION_FIELDS.except(:ship_id))

    text = row(ship, config: unmapped)[F[:justification_additional]]

    assert_equal "Reviewed in Battletown by Armand on 12/2/2026. Approved 4 hours of the 4 hours of Hackatime time coded on this project from 11/20/2026 to 11/24/2026. " \
                 "Each Battletown ship counts only the time since the project's previous ship.\n\n" \
                 "14 commits by the user for this ship (3.5 per approved hour). AI coding time is 1 hour of the coded time (25%), counted at a third. " \
                 "Art time (designing and Lapse) is 0.5 hours of the coded time, counted up to 30% of the approved hours. No deflation was applied.\n\n" \
                 "Battletown reference: ship-#{ship.id}-bt.", text
    assert_no_match(/Checks the reviewer|Review in Battletown:|player/, text)
    assert_no_match(/ \n|\n |  |\A\s|\s\z/, text)
    assert text.end_with?("Battletown reference: ship-#{ship.id}-bt.")
  end

  def raised_ai_sentence(reason)
    ship = approved_ship(coded: 4 * 3600, approved: 4 * 3600)
    ship.update_columns(ai_coding_seconds: 3600, reviewer_ai_hours: 2, reviewer_ai_reason: reason)
    row(ship)[F[:justification_additional]][/Hackatime reported.*?(?=\s*(?:Art time|No deflation|\z))/m]
  end

  test "the raised-AI sentence ends with exactly one period when the reviewer's reason already has one" do
    assert_equal "Hackatime reported 1 hour; the reviewer raised it: AI is declared in the readme. And some of the code seems AI generated.",
                 raised_ai_sentence("AI is declared in the readme. And some of the code seems AI generated.")
  end

  test "the raised-AI sentence gets a period when the reason has no closing punctuation" do
    assert_equal "Hackatime reported 1 hour; the reviewer raised it: the readme names Copilot.", raised_ai_sentence("the readme names Copilot")
  end

  test "the raised-AI sentence adds nothing after a reason that ends in a question mark or exclamation mark" do
    assert_equal "Hackatime reported 1 hour; the reviewer raised it: is this not AI?", raised_ai_sentence("is this not AI?")
    assert_equal "Hackatime reported 1 hour; the reviewer raised it: plainly AI!", raised_ai_sentence("plainly AI!")
  end

  test "the raised-AI sentence strips trailing spaces and newlines from the reason" do
    assert_equal "Hackatime reported 1 hour; the reviewer raised it: looks generated.", raised_ai_sentence("looks generated.  ")
    assert_equal "Hackatime reported 1 hour; the reviewer raised it: looks generated.", raised_ai_sentence("looks generated\n")
  end

  test "the raised-AI sentence with no reason ends the reviewer raised it." do
    assert_equal "Hackatime reported 1 hour; the reviewer raised it.", raised_ai_sentence(nil)
    assert_equal "Hackatime reported 1 hour; the reviewer raised it.", raised_ai_sentence("  ")
  end

  test "one commit is singular" do
    ship = approved_ship(coded: 2 * 3600, approved: 2 * 3600)
    review_facts(ship, commits: 1)

    assert_includes row(ship)[F[:justification_additional]], "\n\n1 commit by the user for this ship (0.5 per approved hour)."
  end

  test "the reviewer is named by first name, then by the first word of the display name, then not at all" do
    ship = approved_ship
    opening = ->(text) { text.lines.first.strip }

    ship.reviewer.update_columns(first_name: " Pat ", display_name: "Somebody Else")
    assert_match(/\AReviewed in Battletown by Pat on 12\/2\/2026\./, opening.call(UnifiedYsws::Row.additional(ship)))
    ship.reviewer.update_columns(first_name: nil, display_name: "Ada Lovelace")
    assert_match(/\AReviewed in Battletown by Ada on 12\/2\/2026\./, opening.call(UnifiedYsws::Row.additional(ship)))
    ship.reviewer.update_columns(first_name: " ", display_name: "")
    assert_match(/\AReviewed in Battletown on 12\/2\/2026\./, opening.call(UnifiedYsws::Row.additional(ship)))
  end

  test "a cut ship with no commit count and no AI figure is one paragraph, then the reference with no empty paragraph between" do
    ship = approved_ship
    unmapped = @config.with(fields: UnifiedAirtableHelper::SUBMISSION_FIELDS.except(:ship_id))

    text = row(ship, config: unmapped)[F[:justification_additional]]

    assert_equal "#{UnifiedYsws::Row.additional(ship)}\n\nBattletown reference: ship-#{ship.id}-bt.", text
    assert_not_includes UnifiedYsws::Row.additional(ship), "\n", "paragraph one only, no trailing blank line"
    assert_equal 2, text.split("\n\n").size
  end

  test "an older approval says nothing it did not store" do
    ship = approved_ship
    ship.update_columns(review_record: { "answers" => { "name" => "yes", "demo" => "yes" }, "inputs" => {} })

    text = row(ship)[F[:justification_additional]]

    assert_not_includes text, "Checks the reviewer"
    assert_not_includes text, "commits by the user"
    assert_not_includes text, "AI coding"
    assert_not_includes text, "No deflation was applied.", "this ship was cut"
  end

  test "a self-reported commit count says so in the user's words" do
    ship = approved_ship(coded: 4 * 3600, approved: 4 * 3600)
    review_facts(ship, commits: 5)
    record = ship.review_record.deep_dup
    record["facts"]["commits_self_reported"] = true
    ship.update_columns(review_record: record)

    assert_includes row(ship)[F[:justification_additional]], "The user does not use GitHub: these are the times they pressed \"I've committed\", not GitHub commits."
  end

  test "a ship that counted Lapse time lists the figures in the additional justification and in the alternate tracking method" do
    ship = approved_ship(coded: 6 * 3600, approved: 5.5 * 3600)
    ship.update_columns(art_seconds: 3 * 3600, lapse_seconds: 2 * 3600, reviewer_lapse_hours: 1.5, reviewer_lapse_coding_hours: 0.5)

    fields = row(ship)

    assert_includes fields[F[:justification_additional]], "Lapse: 2 hours of Lapse recordings in the coded time, of which 1 hour counted as art, 0.5 hours counted as coding, 0.5 hours not counted"
    assert_includes fields[F[:justification_alternate]], "Hackatime for coding time, plus Lapse recordings: 2 hours of Lapse recordings in the coded time, of which 1 hour counted as art"
  end

  test "without Lapse time the alternate tracking method is not sent, and neither when its field id is not set" do
    ship = approved_ship
    assert_not row(ship).key?(F[:justification_alternate])

    ship.update_columns(art_seconds: 3600, lapse_seconds: 3600)
    unmapped = @config.with(fields: UnifiedAirtableHelper::SUBMISSION_FIELDS.except(:justification_alternate))
    assert row(ship).key?(F[:justification_alternate])
    assert_not row(ship, config: unmapped).values.any? { |value| value.to_s.start_with?("Hackatime for coding time") }
    assert unmapped.configured?
  end

  test "a ship approved over a flagged check says why" do
    ship = approved_ship
    ship.update_columns(approval_overrides: { "duplicate_code" => "Same team, same repo." })

    assert_includes row(ship)[F[:justification_additional]], "Approved although a check had flagged it: duplicate code (Same team, same repo.)."
  end

  test "what the review page saves is whitelisted before it is kept with the approval" do
    ship = approved_ship
    ship.review_draft = { "inputs" => { "checks" => { "name" => "yes", "evil" => "yes", "demo" => "maybe", "asked_1" => "yes" }, "commits" => "7", "repo" => "<b>", "originality" => "clear" } }

    assert_equal({ "checks" => { "name" => "yes", "asked_1" => "yes" }, "commits" => 7, "originality" => "clear" }, Ships::ReviewCarry.record(ship)["facts"])
  end
end
