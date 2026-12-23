require "test_helper"
require_relative "../../support/ships_test_support"

# The two ways a reviewer sends a ship back: Ships::RequestChanges (the notes are to-dos for the next ship, the hours are free) and Ships::Reject (the
# project can't be shipped again, the hours stay spent).
class Ships::TwoOutcomesTest < ActiveSupport::TestCase
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }

  setup do
    @user = users(:onboarded)
    @reviewer = users(:new_user)
    @project = make_project(@user)
    code(@user, D[9], 2 * HOUR)
    @ship = submit_ship(@project)
  end

  def events(name)
    captured = []
    subscriber = ActiveSupport::Notifications.subscribe(name) { |*args| captured << args.last }
    yield
    captured
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  test "changes needed keeps each to-do, joins them into the reason, frees the hours and emits its own event" do
    payloads = events("ship_changes_needed.battletown") do
      result = Ships::RequestChanges.call(ship: @ship, reviewer: @reviewer, todos: [ "Make the demo link open the game", "Add a line to the README on how to play" ])
      assert_predicate result, :changes_needed?
    end
    @ship.reload

    assert_equal [ { ship_id: @ship.id } ], payloads
    assert_equal "changes_needed", @ship.status
    assert_equal [ "Make the demo link open the game", "Add a line to the README on how to play" ], @ship.review_todos
    assert_equal "Make the demo link open the game; Add a line to the README on how to play", @ship.rejection_reason
    assert_not @ship.hours_spent
    assert_not_includes Ship.window_taken, @ship
    assert_equal 2 * HOUR, Ships::Window.call(@project).seconds, "the hours are free to ship again"
    assert_nil @project.rejected_ship
  end

  test "rejecting keeps the reason, spends the hours for good and closes the project" do
    payloads = events("ship_rejected.battletown") do
      assert_predicate Ships::Reject.call(ship: @ship, reviewer: @reviewer, reason: "This is not a real project"), :rejected?
    end
    @ship.reload

    assert_equal [ { ship_id: @ship.id } ], payloads
    assert_equal "rejected", @ship.status
    assert_empty @ship.review_todos
    assert @ship.hours_spent
    assert_includes Ship.window_taken, @ship
    assert_equal 0, Ships::Window.call(@project).seconds
    assert_equal @ship, @project.rejected_ship
    assert_not_predicate @project, :deletable?
  end

  test "a rejected project refuses a new ship, and a draft, even when hours are coded later" do
    Ships::Reject.call(ship: @ship, reviewer: @reviewer, reason: "No")
    code(@user, D[10], 2 * HOUR)

    assert_raises(Ships::Submit::ProjectRejected) { submit_ship(@project) }
    assert_raises(Ships::Submit::ProjectRejected) { submit_ship(@project, submit: false) }
    assert_equal 1, @project.ships.count
  end

  test "a ship rejected before this change (no hours_spent flag) still closes its project and keeps its hours" do
    @ship.update_columns(status: "rejected", rejection_reason: "Old rejection", reviewed_at: Time.current)

    assert_equal @ship, @project.rejected_ship
    assert_equal 0, Ships::Window.call(@project).seconds
  end

  test "an older rejected ship does not close a project whose newest ship is not rejected" do
    @ship.update_columns(status: "rejected", rejection_reason: "Old rejection", reviewed_at: Time.current)
    newer = @project.ships.build(@ship.attributes.except("id", "status", "rejection_reason", "reviewed_at", "hours_spent", "claimed_by_id", "claimed_at").merge("status" => "withdrawn"))
    newer.save!(validate: false)
    assert_equal @ship, @project.rejected_ship, "a withdrawn ship is not a decision"
    newer.update_columns(status: "approved", approved_seconds: HOUR, reviewed_at: Time.current, submitted_at: 1.minute.from_now)
    assert_nil @project.rejected_ship
  end

  test "both need their words, the limits hold, and neither takes a ship that is not waiting" do
    assert_raises(Ships::RequestChanges::Invalid) { Ships::RequestChanges.todos_from(preset: "", note: " \n ") }
    assert_raises(Ships::RequestChanges::Invalid) { Ships::RequestChanges.todos_from(preset: "", note: (1..Ship::TODO_MAX + 1).map { |n| "Fix thing #{n}" }.join("\n")) }
    assert_raises(Ships::RequestChanges::Invalid) { Ships::RequestChanges.todos_from(preset: "", note: "x" * (Ship::CHANGES_MAX + 1)) }
    assert_raises(Ships::Reject::Invalid) { Ships::Reject.reason_from(preset: "", note: "") }
    assert_equal [ "Make the demo link open the game", "Add a README" ], Ships::RequestChanges.todos_from(preset: "", note: "- Make the demo link open the game\n\n2. Add a README\n")

    Ships::Reject.call(ship: @ship, reviewer: @reviewer, reason: "No")
    assert_equal :unavailable, Ships::RequestChanges.call(ship: @ship, reviewer: @reviewer, todos: [ "Too late" ]).status
    assert_equal :unavailable, Ships::Reject.call(ship: @ship, reviewer: @reviewer, reason: "Again").status
  end

  test "the player's own ship cannot be decided by themselves, either way" do
    assert_raises(Ships::Reject::OwnShip) { Ships::RequestChanges.call(ship: @ship, reviewer: @user, todos: [ "No" ]) }
    assert_raises(Ships::Reject::OwnShip) { Ships::Reject.call(ship: @ship, reviewer: @user, reason: "No") }
  end

  test "the reviewer's notes are the to-dos, a marked list, or a quote with one box for free text, and are never cut into sentences" do
    @ship.update!(status: "changes_needed", rejection_reason: "A; B", review_todos: [ "Make the demo link open the game", "Add a README line" ], reviewed_at: Time.current)
    notes = Ships::ReviewerNotes.for(@ship)
    assert_equal [ "Make the demo link open the game", "Add a README line" ], notes.checks
    assert_nil notes.quote

    paragraph = "The demo link opens a blank page. Please check it on a phone. Also the README is empty."
    @ship.update_columns(review_todos: [], rejection_reason: paragraph)
    notes = Ships::ReviewerNotes.for(@ship)
    assert_equal paragraph, notes.quote
    assert_equal [ "I did what the reviewer asked" ], notes.checks

    @ship.update_columns(rejection_reason: "- Fix the demo link - Add a README line")
    assert_equal [ "Fix the demo link", "Add a README line" ], Ships::ReviewerNotes.for(@ship).checks
  end

  test "a review that fails a dozen checks sends: more than eight to-dos and about 2500 characters are kept whole, and a rejection reason still stops at 1000" do
    todos = Array.new(12) { |index| "Fix part #{index + 1} of the project: #{'and tell us where you did it. ' * 6}".squish.first(210) }
    note = todos.join("\n")
    assert_operator Ships::RequestChanges.reason_from(todos).length, :>, 2000
    parsed = Ships::RequestChanges.todos_from(preset: "", note: note)
    assert_equal 12, parsed.size
    result = Ships::RequestChanges.call(ship: @ship, reviewer: @reviewer, todos: parsed)
    assert result.changes_needed?
    assert_equal parsed, @ship.reload.review_todos
    assert_equal Ships::RequestChanges.reason_from(parsed), @ship.rejection_reason
    assert_raises(Ships::RequestChanges::Invalid) { Ships::RequestChanges.todos_from(preset: "", note: (Array.new(Ship::TODO_MAX + 1) { |i| "Thing number #{i}" }).join("\n")) }
    assert_raises(Ships::RequestChanges::Invalid) { Ships::RequestChanges.todos_from(preset: "", note: (1..25).map { |n| "#{n} #{"x" * 200}" }.join("\n")) }
    assert_raises(Ships::Reject::Invalid) { Ships::Reject.reason_from(preset: "", note: "y" * (Ship::REASON_MAX + 1)) }
  end

  test "the same to-do twice is kept once, the first" do
    todos = Ships::RequestChanges.todos_from(preset: "", note: "Add a README\nFix the demo\n- add a  readme\n2. FIX THE DEMO\nCommit more")
    assert_equal [ "Add a README", "Fix the demo", "Commit more" ], todos
  end

  test "a line break inside a to-do arrives as U+2028 and is kept as a newline: pieces are squished, blank ones dropped, one-line text takes a space" do
    note = "- Fix the demo\u2028  and   tell us where\n2. Add a README\u2028\u2028\u2028with a screenshot\u2028\n\u2028Just this\u2028"
    todos = Ships::RequestChanges.todos_from(preset: "", note: note)
    assert_equal [ "Fix the demo\nand tell us where", "Add a README\nwith a screenshot", "Just this" ], todos
    assert_equal "Fix the demo and tell us where; Add a README with a screenshot; Just this", Ships::RequestChanges.reason_from(todos)

    assert_equal [ "Fix the demo\nand tell us where" ], Ships::RequestChanges.todos_from(preset: "", note: "Fix the demo\nand tell us where".gsub("\n", "\u2028")), "a break alone is not a new to-do"
    assert_equal [ "Fix the demo\nthen add a README" ], Ships::RequestChanges.todos_from(preset: "", note: "Fix the demo\u2028then add a README\n- fix the  demo then add a README"), "with or without the break it is the same to-do"
  end

  test "a to-do with a break is stored whole, is valid, and reads back the same" do
    todos = Ships::RequestChanges.todos_from(preset: "", note: "Fix the demo\u2028and tell us where\nAdd a README")
    assert Ships::RequestChanges.call(ship: @ship, reviewer: @reviewer, todos: todos).changes_needed?
    @ship.reload
    assert @ship.valid?
    assert_equal [ "Fix the demo\nand tell us where", "Add a README" ], @ship.review_todos
    assert_equal "Fix the demo and tell us where; Add a README", @ship.rejection_reason
    assert_equal [ "Fix the demo\nand tell us where", "Add a README" ], Ships::ReviewerNotes.for(@ship).checks
  end
end
