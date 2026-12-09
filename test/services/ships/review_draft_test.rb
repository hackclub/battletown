require "test_helper"
require_relative "../../support/ships_test_support"

# The review page's draft (Ships::ReviewDraft): the page's autosave and a pre-review by Claude write it the same way, and a suggestion never takes the
# place of a reviewer's own answer.
class Ships::ReviewDraftTest < ActiveSupport::TestCase
  include ShipsTestSupport

  KEYS = %w[name screenshot readme demo time ai].freeze

  setup do
    @teen = users(:new_user)
    @reviewer = users(:onboarded)
    project = make_project(@teen)
    code(@teen, Date.new(2026, 11, 9), HOUR)
    @ship = submit_ship(project)
  end

  def suggest(**args) = Ships::ReviewDraft.suggest!(@ship, keys: KEYS, by: @reviewer, **{ answers: {} }.merge(args))

  test "a pre-review saves its answers and reasons apart from a reviewer's, and says who made them" do
    result = suggest(answers: { "name" => { "answer" => "yes", "reason" => "First and last name." }, "demo" => { "answer" => "no", "reason" => "The link 404s." } },
                     todos: [ "Fix your playable link", "  " ], technical_features: "A physics engine.")

    assert_equal %w[name demo], result.suggested
    assert_equal "saved", result.note
    assert_equal "saved", result.technical_features
    draft = @ship.reload.review_draft
    assert_equal({ "name" => "yes", "demo" => "no" }, draft["suggested"])
    assert_equal({ "name" => "First and last name.", "demo" => "The link 404s." }, draft["reasons"])
    assert_equal "claude", draft["suggested_by"]
    assert_nil draft["answers"], "a suggestion is not a reviewer's answer"
    assert_equal "- Fix your playable link", draft["note"]
    assert_equal "A physics engine.", draft["technical_features"]
    assert_equal @reviewer.id, @ship.review_draft_updated_by_id
  end

  test "a check a reviewer answered, and a note they wrote, are never replaced" do
    @ship.update_columns(review_draft: { "answers" => { "name" => "no" }, "note" => "- Use your real name", "technical_features" => "" })
    result = suggest(answers: { "name" => { "answer" => "yes" }, "readme" => { "answer" => "yes" } }, todos: [ "Something else" ], technical_features: "Shaders")

    assert_equal %w[name], result.answered_by_reviewer
    assert_equal %w[readme], result.suggested
    assert_equal "kept_reviewers", result.note
    assert_equal "saved", result.technical_features, "an empty field is not a reviewer's text"
    draft = @ship.reload.review_draft
    assert_equal({ "name" => "no" }, draft["answers"])
    assert_equal "- Use your real name", draft["note"]
    assert_equal({ "readme" => "yes" }, draft["suggested"])
  end

  test "the same pre-review twice changes nothing the second time" do
    args = { answers: { "time" => { "answer" => "yes", "reason" => "Matches." } }, todos: [ "A" ] }
    assert suggest(**args).changed
    saved_at = @ship.reload.review_draft_updated_at

    again = suggest(**args)
    assert_not again.changed
    assert_equal %w[time], again.unchanged
    assert_equal "unchanged", again.note
    assert_equal saved_at, @ship.reload.review_draft_updated_at
  end

  test "an unknown check is reported, and a bad answer or a long reason is refused" do
    assert_equal %w[quest_99], suggest(answers: { "quest_99" => { "answer" => "yes" } }).unknown
    assert_raises(Ships::ReviewDraft::Invalid) { suggest(answers: { "name" => { "answer" => "maybe" } }) }
    assert_raises(Ships::ReviewDraft::Invalid) { suggest(answers: { "name" => { "answer" => "yes", "reason" => "x" * 201 } }) }
    assert_raises(Ships::ReviewDraft::Invalid) { suggest(todos: Array.new(Ship::TODO_MAX + 1) { "Do #{it}" }) }
  end

  test "only a waiting ship takes a pre-review" do
    @ship.update_columns(status: "withdrawn")
    assert_raises(Ships::ReviewDraft::Invalid) { suggest(answers: { "name" => { "answer" => "yes" } }) }
  end

  test "the page's autosave keeps suggestions, minus the checks the reviewer answered or took back" do
    suggest(answers: { "name" => { "answer" => "yes", "reason" => "ok" }, "demo" => { "answer" => "no" }, "time" => { "answer" => "yes" } })

    Ships::ReviewDraft.save(@ship, { "answers" => { "demo" => "yes" }, "outcome" => "approve" }, by: @reviewer, dismissed: [ "time" ])
    draft = @ship.reload.review_draft
    assert_equal({ "demo" => "yes" }, draft["answers"])
    assert_equal({ "name" => "yes" }, draft["suggested"])
    assert_equal({ "name" => "ok" }, draft["reasons"])
    assert_equal "claude", draft["suggested_by"]

    Ships::ReviewDraft.save(@ship, { "answers" => { "demo" => "yes", "name" => "no" } }, by: @reviewer)
    assert_nil @ship.reload.review_draft["suggested"], "no suggestion left, so none of its keys"
  end

  test "the page's autosave refuses to overwrite another reviewer's newer draft unless forced" do
    other = users(:new_user)
    @ship.update_columns(review_draft: { "answers" => { "name" => "yes" } }, review_draft_updated_at: Time.current, review_draft_updated_by_id: other.id)
    result = Ships::ReviewDraft.save(@ship, { "answers" => { "name" => "no" } }, by: @reviewer, base: 1.hour.ago.iso8601)
    assert_kind_of Ships::ReviewDraft::Conflict, result
    assert_kind_of Ships::ReviewDraft::Saved, Ships::ReviewDraft.save(@ship, { "answers" => { "name" => "no" } }, by: @reviewer, base: 1.hour.ago.iso8601, force: true)
    assert_raises(Ships::ReviewDraft::TooLarge) { Ships::ReviewDraft.save(@ship, { "note" => "x" * 20_000 }, by: @reviewer, force: true) }
  end
end
