require "test_helper"
require_relative "../../support/dms_helper"

class Dms::AssignerTest < ActiveSupport::TestCase
  include DmsHelper

  Fake = Struct.new(:id)

  def users(count) = Array.new(count) { |i| Fake.new(100_000 + i) }

  def split_dm(**attrs) = create_dm(variants: [ { label: "a", body: "A", weight: 1 }, { label: "b", body: "B", weight: 3 } ], **attrs)

  test "the same person, message and test always get the same answer" do
    msg = split_dm(holdout_percent: 20, test_started_at: Time.utc(2026, 12, 9))
    first = users(50).map { |u| Dms::Assigner.assign(user: u, message: msg).then { |a| [ a.holdout?, a.variant&.label ] } }
    again = users(50).map { |u| Dms::Assigner.assign(user: u, message: msg.reload).then { |a| [ a.holdout?, a.variant&.label ] } }
    assert_equal first, again
  end

  test "the bucket is a SHA-256 of user, key and test start, so it does not depend on the process" do
    msg = split_dm(test_started_at: Time.utc(2026, 12, 9))
    expected = Digest::SHA256.hexdigest("100000:cheer:#{Time.utc(2026, 12, 9).to_i}")[0, 8].to_i(16) % 10_000
    assert_equal expected, Dms::Assigner.bucket(Fake.new(100_000), msg)
  end

  test "the holdout share follows holdout_percent" do
    msg = split_dm(holdout_percent: 10)
    held = users(4000).count { |u| Dms::Assigner.assign(user: u, message: msg).holdout? }
    assert_in_delta 400, held, 60
  end

  test "no holdout at 0 percent and everyone at 100 percent" do
    plain = split_dm
    assert(users(200).none? { |u| Dms::Assigner.assign(user: u, message: plain).holdout? })
    all = create_dm(key: "everyone_held", holdout_percent: 100)
    assert(users(200).all? { |u| Dms::Assigner.assign(user: u, message: all).holdout? })
  end

  test "variants split by weight" do
    msg = split_dm
    counts = users(4000).map { |u| Dms::Assigner.assign(user: u, message: msg).variant.label }.tally
    assert_in_delta 1000, counts["a"], 150
    assert_in_delta 3000, counts["b"], 150
  end

  test "a new test start reshuffles who is held out" do
    msg = split_dm(holdout_percent: 30, test_started_at: Time.utc(2026, 12, 9))
    people = users(300)
    before = people.map { |u| Dms::Assigner.assign(user: u, message: msg).holdout? }
    msg.update!(test_started_at: Time.utc(2026, 12, 10))
    assert_not_equal before, people.map { |u| Dms::Assigner.assign(user: u, message: msg).holdout? }
  end

  test "a winner goes to everyone with no holdout" do
    msg = split_dm(holdout_percent: 50)
    msg.update!(winner_variant: msg.variants.find_by!(label: "a"))
    results = users(300).map { |u| Dms::Assigner.assign(user: u, message: msg) }
    assert(results.none?(&:holdout?))
    assert_equal [ "a" ], results.map { |r| r.variant.label }.uniq
  end

  test "an inactive winner gives no variant rather than a different one" do
    msg = split_dm
    winner = msg.variants.find_by!(label: "a")
    msg.update!(winner_variant: winner)
    winner.update!(active: false)
    assert_nil Dms::Assigner.assign(user: Fake.new(1), message: msg.reload).variant
  end

  test "only active variants are given out" do
    msg = split_dm
    msg.variants.find_by!(label: "b").update!(active: false)
    assert_equal [ "a" ], users(100).map { |u| Dms::Assigner.assign(user: u, message: msg).variant.label }.uniq
  end
end
