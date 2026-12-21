require "test_helper"
require_relative "../../support/ships_test_support"

# The Unified YSWS DB part of the originality check: a project the same person already shipped in another program and has since continued is a note,
# not a flag (Hack Club's handbook allows an updated project in another program; Battletown counts only the ship's own window).
class Ships::OriginalityTest < ActiveSupport::TestCase
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @project = make_project(@user)
    @ship = Ship.create!(user: @user, project: @project, status: "submitted", description: "d", repo_url: REPO, coded_seconds: 7200,
                         window_start_date: Date.new(2026, 12, 12), window_end_date: Date.new(2026, 12, 13),
                         daily_seconds: { "2026-12-12" => 3600, "2026-12-13" => 3600 }, submitted_at: Time.current)
  end

  def claim(approved_at, same_person: true, hours: nil, programs: [ "beest" ], kinds: [ "code_url" ], possible: nil)
    possible = approved_at.nil? || Date.iso8601(approved_at) >= Date.new(2026, 12, 12) if possible.nil?
    UnifiedYsws::DoubleClaim::Claim.new(record_id: "rec#{SecureRandom.hex(4)}", programs: programs, approved_at: approved_at, created_at: nil, hours: hours, kinds: kinds,
                                        ties: [ "same code URL" ], phrases: [ "the same code URL" ], possible: possible, same_person: same_person)
  end

  def check(*claims)
    verdict = UnifiedYsws::DoubleClaim::Verdict.new(status: :checked, claims: claims, recent: 0, reason: nil)
    Ships::Originality.call(@ship, info: { fork: false }, lookup: ->(_) { verdict })
  end

  test "the same person's earlier records in another program are notes: the project was continued, nothing is flagged" do
    result = check(claim("2026-06-26", hours: 12.0), claim("2026-07-23", hours: 12.0))
    assert_equal "clear", result[:status]
    assert_empty result[:flags]
    assert_equal 2, result[:notes].size
    assert_equal "Continued project: already in the Unified YSWS DB from beest (approved 2026-07-23, 12 h). This ship counts only 2026-12-12 to 2026-12-13, after that record",
                 result[:notes].last
  end

  test "hours are left out of the note when the record has none" do
    assert_equal "Continued project: already in the Unified YSWS DB from beest (approved 2026-07-23). This ship counts only 2026-12-12 to 2026-12-13, after that record",
                 check(claim("2026-07-23"))[:notes].first
  end

  test "an earlier record of the same person tied by the playable link is a note too" do
    result = check(claim("2026-07-23", kinds: [ "playable_url" ]))
    assert_equal [ "clear", [] ], [ result[:status], result[:flags] ]
    assert_match(/\AContinued project:/, result[:notes].first)
  end

  test "the same person approved on the ship's first day or after it is still a possible double claim" do
    [ "2026-12-12", "2026-12-14", nil ].each do |date|
      result = check(claim(date))
      assert_equal "flagged", result[:status], date.inspect
      assert_match(/possible double claim/, result[:flags].sole)
      assert_empty result[:notes].grep(/Continued project/)
    end
  end

  test "another person's earlier record of the same code URL or link is flagged as before" do
    other = check(claim("2026-07-23", same_person: false))
    assert_equal [ "The Unified YSWS DB already has this code URL: beest (2026-07-23)" ], other[:flags]
    assert_equal "flagged", other[:status]
    link = check(claim("2026-07-23", same_person: false, kinds: [ "playable_url" ]))
    assert_equal [ "The Unified YSWS DB already has this playable link: beest (2026-07-23)" ], link[:flags]
  end

  test "a mix of an earlier record of the same person and another person's record is flagged, and the continued note stays" do
    result = check(claim("2026-07-23", hours: 5.5), claim("2026-05-01", same_person: false, programs: [ "other" ]))
    assert_equal "flagged", result[:status]
    assert_equal [ "The Unified YSWS DB already has this code URL: other (2026-05-01)" ], result[:flags]
    assert_match(/\AContinued project: .*beest \(approved 2026-07-23, 5\.5 h\)/, result[:notes].first)
  end

  test "the continued note carries no email" do
    assert_no_match(/example\.com/i, check(claim("2026-07-23")).to_json)
  end
end
