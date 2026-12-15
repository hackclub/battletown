require "test_helper"
require_relative "../../support/ships_test_support"

class Projects::OverviewTest < ActiveSupport::TestCase
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @user.projects.destroy_all
    @date = Hours::Days.today(@user.time_zone)
  end

  def overview = Projects::Overview.for(@user.reload)
  def row(project) = overview.rows.find { |r| r.project == project }
  def step(project) = row(project).next_step&.kind

  test "a project with no Hackatime project is asked to link one, then to add a git link" do
    project = Project.create!(user: @user, name: "Bare", kind: "game")
    assert_equal :link_hackatime, step(project)
    project.hackatime_links.create!(user_id: @user.id, hackatime_project: "bare", link_method: "manual")
    assert_equal :add_git_link, step(project)
  end

  test "with a git link and time to ship, the next step is to ship; with nothing to ship it is none" do
    project = make_project(@user, hackatime: "space-farm")
    project.update!(repo_url: REPO)
    assert_nil step(project)
    code(@user, @date, 1800)
    assert_equal :ship, step(project)
    assert_equal 1800, row(project).unshipped_seconds
  end

  test "a ship waiting for review is the next step once nothing is left to ship" do
    project = make_project(@user, hackatime: "space-farm")
    project.update!(repo_url: REPO)
    code(@user, @date - 3, 1800)
    ship = submit_ship(project)
    row = row(project)
    assert_equal :view_ship, row.next_step.kind
    assert_equal ship_path_for(ship), row.next_step.path
    assert_equal 1, row.ship_count
    assert_equal ship.id, row.latest_ship.id
    assert_equal [ ship.id ], row.ships.map(&:id)
  end

  test "a draft comes before linking, a ship sent back comes before everything" do
    project = make_project(@user, hackatime: "space-farm")
    code(@user, @date - 3, 1800)
    ship = submit_ship(project, submit: false)
    assert_equal :continue_draft, step(project)
    ship.destroy!
    sent = submit_ship(project)
    sent.update_columns(status: "changes_needed", reviewed_at: Time.current, rejection_reason: "fix", review_todos: [])
    draft_free = row(project)
    assert_equal :fix_ship, draft_free.next_step.kind
    assert_includes draft_free.next_step.path, "from=#{sent.id}"
  end

  test "states: the active project, other live ones, a rejected one and archived ones, with the lists and the limits" do
    active = make_project(@user, name: "A", hackatime: "a")
    other = make_project(@user, name: "B", hackatime: "b")
    closed = make_project(@user, name: "C", hackatime: "c")
    code(@user, @date - 3, 600, hackatime: "c")
    submit_ship(closed).update_columns(status: "rejected", reviewed_at: Time.current, rejection_reason: "no")
    old = make_project(@user, name: "D", hackatime: "d")
    old.archive!
    view = overview
    assert_equal %i[active live closed], view.live_rows.map(&:state)
    assert_equal %i[archived], view.archived_rows.map(&:state)
    assert_equal active, view.active_row.project
    assert_nil view.rows.find { |r| r.project == closed }.next_step
    assert_nil view.rows.find { |r| r.project == old }.next_step
    assert view.can_add?
    assert_not view.any_approved_ship?
    assert_equal [ "Your project" ], [ Project.new.display_name ]
  end

  test "any_approved_ship? and the project limit" do
    project = make_project(@user, hackatime: "space-farm")
    code(@user, @date - 3, 1800)
    submit_ship(project).update_columns(status: "approved", approved_seconds: 1800, reviewed_at: Time.current)
    assert overview.any_approved_ship?
    (Project::MAX_PER_USER - 1).times { |i| Project.create!(user: @user, name: "P#{i}", kind: "game") }
    assert_not overview.can_add?
  end

  test "the rows are immutable and their ships are loaded" do
    project = make_project(@user, hackatime: "space-farm")
    row = row(project)
    assert_raises(NoMethodError) { row.project = 1 }
    assert_predicate row.ships, :frozen?
    assert_equal "Space Farm", row.display_name
  end

  def ship_path_for(ship) = Rails.application.routes.url_helpers.ship_path(ship)
end
