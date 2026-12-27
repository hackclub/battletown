require "test_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/bosses_helper"

# A player can ship again while their previous ship on the same project is still waiting: a project holds one waiting ship plus a draft, or two
# waiting ships. The new window holds only hours no counting ship has taken, and hours that a sent-back or withdrawn ship gives back land in the next
# ship (they are before the later ship's last date, so "after the last date" alone would lose them).
class Ships::TwoOpenShipsTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include BossesHelper

  D = ->(day) { Date.new(2026, 11, day) }

  setup do
    @user = users(:onboarded)
    @reviewer = users(:new_user)
    @project = make_project(@user)
    @boss = make_boss(hp: 5000)
    code(@user, D[9], 2 * HOUR)
    @first = submit_ship(@project)
    code(@user, D[10], 3 * HOUR)
    @second = submit_ship(@project)
  end

  def dates(ship) = ship.window_dates

  test "two waiting ships have separate windows and both sit on the live boss" do
    assert_predicate @second, :persisted?
    assert_equal [ D[9] ], dates(@first)
    assert_equal [ D[10] ], dates(@second)
    assert_empty dates(@first) & dates(@second)
    assert_equal [ @boss.id, @boss.id ], [ @first.boss_id, @second.boss_id ]
    assert_equal 5 * HOUR, Bosses::Damage.raw_seconds(@boss)
  end

  test "a draft can stand beside a waiting ship, and a third open ship is refused" do
    @second.update_columns(status: "withdrawn")
    code(@user, D[11], HOUR)
    draft = submit_ship(@project, submit: false)
    assert_predicate draft, :status_draft?
    assert_equal [ D[10], D[11] ], dates(draft), "the draft holds every hour no waiting ship has"
    assert_raises(Ships::Submit::AlreadyOpen) { submit_ship(@project, submit: false) }
  end

  test "the first ship sent back while the second waits: its hours land in the next ship, the second keeps its own" do
    Ships::RequestChanges.call(ship: @first, reviewer: @reviewer, todos: [ "Add a README" ])

    window = Ships::Window.call(@project)
    assert_equal [ D[9] ], window.seconds_by_date.keys
    assert_equal 2 * HOUR, window.seconds
    third = submit_ship(@project)
    assert_predicate third, :persisted?, third.errors.full_messages.to_sentence
    assert_equal [ D[9] ], dates(third)
    assert_empty dates(third) & dates(@second)
    assert_equal 0, Ships::Window.call(@project).seconds, "nothing is counted twice"
  end

  test "the first ship withdrawn while the second waits: its hours land in the next ship" do
    assert Ships::Withdraw.call(ship: @first)

    assert_equal [ D[9] ], Ships::Window.call(@project).seconds_by_date.keys
    code(@user, D[11], HOUR)
    third = submit_ship(@project)
    assert_equal [ D[9], D[11] ], dates(third)
    assert_empty dates(third) & dates(@second)
  end

  test "hours the second ship covers are never given back by the first being sent back" do
    Ships::RequestChanges.call(ship: @first, reviewer: @reviewer, todos: [ "Add a README" ])
    assert_not_includes Ships::Window.call(@project).seconds_by_date.keys, D[10]
  end

  test "rejecting the first ship closes the project and withdraws a draft and a waiting second ship" do
    Ships::Reject.call(ship: @first, reviewer: @reviewer, reason: "Not your own work")

    assert_equal "rejected", @first.reload.status
    assert_equal "withdrawn", @second.reload.status
    assert_equal @first, @project.rejected_ship
    assert_raises(Ships::Submit::ProjectRejected) { submit_ship(@project, submit: false) }
  end

  test "rejecting while a draft stands beside the waiting ship discards the draft too" do
    @second.update_columns(status: "withdrawn")
    code(@user, D[11], HOUR)
    draft = submit_ship(@project, submit: false)

    Ships::Reject.call(ship: @first, reviewer: @reviewer, reason: "Not your own work")

    assert_equal "withdrawn", draft.reload.status
    assert_equal @first, @project.rejected_ship
  end

  test "rejecting succeeds when the project has an unfinished draft with no description and no repository link, and the draft is discarded" do
    @second.update_columns(status: "withdrawn")
    code(@user, D[11], HOUR)
    draft = submit_ship(@project, submit: false, description: nil, repo_url: nil)
    assert_predicate draft, :status_draft?
    assert_nil draft.description
    assert_nil draft.repo_url

    result = Ships::Reject.call(ship: @first, reviewer: @reviewer, reason: "Not your own work")

    assert_predicate result, :rejected?
    assert_equal "rejected", @first.reload.status
    draft.reload
    assert_equal "withdrawn", draft.status
    assert_not_nil draft.submitted_at, "ships_submitted_at_check wants it on every non-draft ship"
  end

  test "a second ship whose boss has already fallen cannot be withdrawn, so it stays for a reviewer" do
    @boss.update_columns(defeated_at: Time.current, ended_at: Time.current)
    make_boss(hp: 5000)

    Ships::Reject.call(ship: @first, reviewer: @reviewer, reason: "Not your own work")

    assert_equal "rejected", @first.reload.status
    assert_equal "submitted", @second.reload.status
    assert_equal @first, @project.rejected_ship, "a ship sent before the rejection does not reopen the project"
  end

  test "the reviewer's to-dos are still asked for when a second ship was sent before the decision" do
    Ships::RequestChanges.call(ship: @first, reviewer: @reviewer, todos: [ "Add a README" ])
    controller = ShipsController.new
    controller.instance_variable_set(:@project, @project)
    assert_equal [ @first ], controller.send(:reviewer_notes_sources, nil), "the waiting second ship was sent before the decision, so it answers nothing"
  end
end
