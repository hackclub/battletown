require "test_helper"
require_relative "../../support/ships_test_support"

# The Unified YSWS DB part of the originality check: a project the same person already shipped in another program and has since continued is a note,
# not a flag (Hack Club's handbook allows an updated project in another program; Battletown counts only the ship's own window).
class Ships::OriginalityTest < ActiveSupport::TestCase
  include ShipsTestSupport

  Entry = UnifiedYsws::Lookup::Entry

  setup do
    @user = users(:onboarded)
    @project = make_project(@user)
    @ship = Ship.create!(user: @user, project: @project, status: "submitted", description: "d", repo_url: REPO, coded_seconds: 7200,
                         window_start_date: Date.new(2026, 12, 12), window_end_date: Date.new(2026, 12, 13),
                         daily_seconds: { "2026-12-12" => 3600, "2026-12-13" => 3600 }, submitted_at: Time.current)
  end

  def entry(approved_at, email: @user.email, hours: nil, programs: [ "beest" ])
    Entry.new(record_id: "rec#{SecureRandom.hex(4)}", program_ids: [ "recOther" ], program_names: programs, approved_at: approved_at, hours: hours, email: email)
  end

  def check(*entries) = Ships::Originality.call(@ship, info: { fork: false }, lookup: ->(_) { entries })

  test "the same person's earlier rows in another program are notes: the project was continued, nothing is flagged" do
    result = check(entry("2026-06-26", hours: 12.0), entry("2026-07-23", hours: 12.0))
    assert_equal "clear", result[:status]
    assert_empty result[:flags]
    assert_equal 2, result[:notes].size
    assert_equal "Continued project: already in the Unified YSWS DB from beest (approved 2026-07-23, 12 h). This ship counts only 2026-12-12 to 2026-12-13, after that record.", result[:notes].last
  end

  test "hours are left out of the note when the entry has none" do
    assert_equal "Continued project: already in the Unified YSWS DB from beest (approved 2026-07-23). This ship counts only 2026-12-12 to 2026-12-13, after that record.",
                 check(entry("2026-07-23"))[:notes].first
  end

  test "the same person approved on the ship's first day or after it is flagged for the reviewer" do
    on_day = check(entry("2026-12-12"))
    assert_equal "flagged", on_day[:status]
    assert_equal [ "This person's beest record for this code URL was approved 2026-12-12, on or after this ship's first day (2026-12-12): check its hours do not cover the same work" ], on_day[:flags]
    after = check(entry("2026-12-14"))
    assert_equal "flagged", after[:status]
    assert_match(/approved 2026-12-14, on or after this ship's first day \(2026-12-12\)/, after[:flags].first)
  end

  test "the same person with no readable approval date is flagged" do
    [ nil, "soon" ].each do |date|
      result = check(entry(date))
      assert_equal "flagged", result[:status], date.inspect
      assert_match(/no readable approval date.*first day \(2026-12-12\): check its hours do not cover the same work/, result[:flags].first)
    end
  end

  test "another person's row, or a row that cannot be matched, is flagged as before" do
    other = check(entry("2026-07-23", email: "someone.else@example.com"))
    assert_equal [ "The Unified YSWS DB already has this code URL: beest (2026-07-23)" ], other[:flags]
    assert_equal "flagged", other[:status]

    assert_equal "flagged", check(entry("2026-07-23", email: nil))[:status]

    @user.update_columns(email: nil)
    assert_equal [ "The Unified YSWS DB already has this code URL: beest (2026-07-23)" ], check(entry("2026-07-23", email: "done@example.com"))[:flags]
  end

  test "a mix of an earlier row of the same person and another person's row is flagged, and the continued note stays" do
    result = check(entry("2026-07-23", hours: 5.5), entry("2026-05-01", email: "someone.else@example.com", programs: [ "other" ]))
    assert_equal "flagged", result[:status]
    assert_equal [ "The Unified YSWS DB already has this code URL: other (2026-05-01)" ], result[:flags]
    assert_match(/\AContinued project: .*beest \(approved 2026-07-23, 5\.5 h\)/, result[:notes].first)
  end

  test "emails match whatever their case, and no email appears in the result" do
    result = check(entry("2026-07-23", email: " DONE@Example.COM "), entry("2026-12-20", email: "Done@example.com"), entry("2026-01-01", email: "stranger@example.com"))
    assert_equal "flagged", result[:status]
    assert_equal 2, result[:flags].size
    assert_equal 1, result[:notes].count { it.start_with?("Continued project:") }
    assert_no_match(/example\.com/i, result.to_json)
  end
end
