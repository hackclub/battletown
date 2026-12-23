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

  test "a pre-review freezes a copy of its suggestions that outlives the draft and carries into the decision's record" do
    suggest(answers: { "name" => { "answer" => "yes", "reason" => "First and last name." }, "demo" => { "answer" => "no", "reason" => "The link 404s." } }, todos: [ "Fix your playable link" ])
    # The reviewer answers "demo" and the draft drops that suggestion; the frozen copy keeps it.
    Ships::ReviewDraft.save(@ship.reload, { "answers" => { "demo" => "yes" }, "note" => "- Fix your playable link" }, by: @reviewer)
    assert_nil @ship.reload.review_draft.dig("suggested", "demo")

    frozen = @ship.review_record["prereview"]
    assert_equal({ "name" => "yes", "demo" => "no" }, frozen["suggested"])
    assert_equal "The link 404s.", frozen.dig("reasons", "demo")
    assert_equal "- Fix your playable link", frozen["note"]
    assert frozen["at"].present?

    # A later pre-review adds to it and withdraws one; a reviewer-typed note is never taken for Claude's.
    suggest(answers: { "readme" => { "answer" => "no", "reason" => "Two lines." }, "name" => { "answer" => "clear" } })
    frozen = @ship.reload.review_record["prereview"]
    assert_equal({ "demo" => "no", "readme" => "no" }, frozen["suggested"])
    assert_equal "- Fix your playable link", frozen["note"]

    @ship.update_columns(review_draft: { "answers" => { "demo" => "yes", "quest_19" => "no", "not a key!" => "yes" }, "note" => "- Fix the link", "inputs" => { "checks" => { "name" => "yes", "demo" => "no" } } })
    record = Ships::ReviewCarry.record(@ship)
    assert_equal frozen, record["prereview"]
    assert_equal({ "name" => "yes", "demo" => "yes", "quest_19" => "no" }, record.dig("final", "answers"))
    assert_equal "- Fix the link", record.dig("final", "note")
    assert_equal "submitted", record.dig("final", "outcome")
  end

  test "a ship nobody pre-reviewed has no frozen copy in its record" do
    assert_nil Ships::ReviewCarry.record(@ship)["prereview"]
    assert_nil Ships::ReviewCarry.record(@ship)["final"], "an empty draft leaves nothing to keep"
    assert_equal({}, @ship.reload.review_record)
  end

  test "a pre-review suggests next-time to-dos for an approval, replaces its own, and never one a reviewer edited" do
    result = suggest(next_time_todos: [ "Upload a new screenshot of what this ship added next time", "  " ])
    assert_equal "saved", result.next_time_todos
    assert result.changed
    draft = @ship.reload.review_draft
    assert_equal "- Upload a new screenshot of what this ship added next time", draft["next_time_todos"]
    assert_equal "- Upload a new screenshot of what this ship added next time", draft["suggested_fields"]["next_time_todos"]
    assert_equal "unchanged", suggest(next_time_todos: [ "Upload a new screenshot of what this ship added next time" ]).next_time_todos

    assert_equal "saved", suggest(next_time_todos: [ "Add a README" ]).next_time_todos
    @ship.update_columns(review_draft: @ship.review_draft.merge("next_time_todos" => "- Their own words"))
    result = suggest(next_time_todos: [ "Something else" ])
    assert_equal "kept_reviewers", result.next_time_todos
    assert_equal "- Their own words", @ship.reload.review_draft["next_time_todos"]
    assert_nil suggest.next_time_todos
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

  test "a later pre-review replaces its OWN to-dos and technical features, but not one a reviewer edited" do
    suggest(todos: [ "First try" ], technical_features: "First features.")
    result = suggest(todos: [ "Second try" ], technical_features: "Second features.")
    assert_equal "saved", result.note
    assert_equal "saved", result.technical_features
    draft = @ship.reload.review_draft
    assert_equal "- Second try", draft["note"]
    assert_equal({ "note" => "- Second try", "technical_features" => "Second features." }, draft["suggested_fields"])

    Ships::ReviewDraft.save(@ship, draft.slice(*Ships::ReviewDraft::KEYS).merge("note" => "- Second try, my words"), by: @reviewer)
    draft = @ship.reload.review_draft
    assert_equal({ "technical_features" => "Second features." }, draft["suggested_fields"], "the edited note is no longer Claude's; the untouched one still is")
    result = suggest(todos: [ "Third try" ], technical_features: "Third features.")
    assert_equal "kept_reviewers", result.note
    assert_equal "saved", result.technical_features
    assert_equal "- Second try, my words", @ship.reload.review_draft["note"]
  end

  test "clear withdraws Claude's own suggestion and never a reviewer's answer" do
    @ship.update_columns(review_draft: { "answers" => { "name" => "no" } })
    suggest(answers: { "demo" => { "answer" => "no", "reason" => "404" }, "time" => { "answer" => "yes", "reason" => "ok" } })
    result = suggest(answers: { "demo" => { "answer" => "clear" }, "name" => { "answer" => "clear" }, "ai" => { "answer" => "clear" } })
    assert_equal %w[demo], result.withdrawn
    assert_equal %w[name], result.answered_by_reviewer
    assert_equal %w[ai], result.unchanged, "nothing of Claude's to withdraw there"
    draft = @ship.reload.review_draft
    assert_equal({ "time" => "yes" }, draft["suggested"])
    assert_equal({ "time" => "ok" }, draft["reasons"])
    assert_equal({ "name" => "no" }, draft["answers"])
    suggest(answers: { "time" => { "answer" => "clear" } })
    assert_nil @ship.reload.review_draft["suggested"], "no suggestion left, none kept"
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

  test "a to-do with a line break goes into the note as U+2028, and the page's note reads back as the same to-do" do
    result = suggest(todos: [ "Fix the demo\nand say where", "Add a README\r\nwith a\ttab", "  ", "Plain" ])
    assert_equal "saved", result.note
    note = @ship.reload.review_draft["note"]
    assert_equal "- Fix the demo\u2028and say where\n- Add a README\u2028with a tab\n- Plain", note
    assert_equal [ "Fix the demo\nand say where", "Add a README\nwith a tab", "Plain" ], Ships::RequestChanges.todos_from(preset: "", note: note)
  end
end
