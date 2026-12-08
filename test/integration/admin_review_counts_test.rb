require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"

# What waits for review is the submitted ships, never projects. The admin dashboard once said "49 projects waiting for review": it counted every
# project nobody had marked in the project review tool (`review_status` unreviewed, the default of every project), shipped or not. Every
# "waiting" number and list staff see must count exactly the submitted ships, and agree with each other.
class AdminReviewCountsTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport

  setup do
    @admin = users(:onboarded)
    @waiting_names = []
    # Projects nobody shipped (most of them: the bug counted all of these).
    8.times { |n| a_project("Idle #{n}") }
    a_project("Draft only").then { |project| a_ship(project, "draft") }
    @waiting_names << a_project("Waiting plain").tap { |project| a_ship(project, "submitted", submitted_at: 3.days.ago) }.name
    flagged_waiting = a_project("Waiting flagged").tap { |project| a_ship(project, "submitted", submitted_at: 1.day.ago) }
    @waiting_names << flagged_waiting.name
    a_project("Approved only").then { |project| a_ship(project, "approved") }
    a_project("Rejected only").then { |project| a_ship(project, "rejected") }
    a_project("Withdrawn only").then { |project| a_ship(project, "withdrawn") }
    # Rejected, fixed and sent again: one project, two ships, one of them waiting.
    @waiting_names << a_project("Sent again").tap { |project| a_ship(project, "rejected") && a_ship(project, "submitted", submitted_at: 2.hours.ago) }.name
    flagged_idle = a_project("Flagged idle")
    [ flagged_waiting, flagged_idle ].each { |project| Projects::Review.flag(project: project, reviewer: @admin, details: "look closer") }
    a_project("Marked OK").then { |project| Projects::Review.ok(project: project, reviewer: @admin) }
  end

  def a_project(name)
    owner = User.create!(hca_uid: "ident!counts-#{SecureRandom.hex(4)}", display_name: "Owner of #{name}")
    Project.create!(user: owner, name: name, kind: "game")
  end

  def a_ship(project, status, submitted_at: 5.days.ago)
    extra = case status
    when "draft" then { submitted_at: nil }
    when "approved" then { approved_seconds: 3600, reviewed_at: Time.current }
    when "rejected" then { rejection_reason: "Needs a README", reviewed_at: Time.current }
    else {}
    end
    insert_ship_sql!(raw_ship_values(project.user, project, status: status, submitted_at: submitted_at, **extra))
  end

  def names_listed = css_select("tbody tr th").map { |cell| cell.children.first.text.strip }

  test "the fixture really has many unmarked projects but only three ships waiting" do
    assert_operator Project.where(review_status: "unreviewed").count, :>=, 14
    assert_equal 3, Ship.waiting.count
  end

  test "the dashboard counts the submitted ships, live, and no card calls a project waiting for review" do
    as_admin(@admin)
    get "/admin"
    assert_select ".admin-total", text: /3\s+waiting/
    assert_select "a.admin-tile[href=?]", "/admin/ships", text: /3\s+Ships waiting/
    assert_select "a.admin-tile[href=?]", "/admin/ships", text: /1 on a flagged project/
    assert_select "a.admin-tile[href=?]", admin_projects_path(review: "flagged"), text: /2\s+Flagged projects/
    assert_no_match(/waiting for review/, response.body)
    assert_not_includes response.body, "projects waiting"

    a_ship(a_project("Just sent"), "submitted", submitted_at: Time.current)
    get "/admin"
    assert_select ".admin-total", text: /4\s+waiting/
  end

  test "the ship queue's waiting chip and waiting rows are the submitted ships" do
    as_admin(@admin)
    get "/admin/ships", params: { status: "submitted" }
    assert_select ".admin-filter", text: "Waiting (3)"
    assert_select "tbody tr", 3
    assert_equal @waiting_names.sort, css_select("tbody tr td[data-label=Project]").map { |cell| cell.children.first.text.strip }.sort
    assert_select "tbody tr td[data-label=Project] .badge", text: "Flagged project", count: 1
  end

  test "the project tool's waiting chip and filter list exactly the projects with a ship waiting" do
    as_admin(@admin)
    get "/admin/projects"
    assert_select ".admin-filter", text: "Ship waiting for review (3)"
    assert_select ".admin-filter", text: /Unreviewed/, count: 0
    assert_select "a[href='/admin/ships']", text: "ship review queue"

    get "/admin/projects", params: { waiting: "yes" }
    assert_equal @waiting_names.sort, names_listed.sort
    assert_select ".admin-filter--current", text: "Ship waiting for review (3)"

    get "/admin/projects", params: { waiting: "no" }
    assert_empty names_listed & @waiting_names
    assert_includes names_listed, "Draft only"
    assert_includes names_listed, "Withdrawn only"

    get "/admin/projects", params: { waiting: "yes", review: "flagged" }
    assert_equal [ "Waiting flagged" ], names_listed
    get "/admin/projects", params: { waiting: "maybe" }
    assert_select "tbody tr", Project.count
  end

  test "a project page links to its waiting ship, and a project with none does not" do
    as_admin(@admin)
    waiting = Project.find_by!(name: "Waiting plain")
    get "/admin/projects/#{waiting.id}"
    assert_select "a[href=?]", "/admin/ships/#{waiting.ships.waiting.sole.id}", text: "Review the waiting ship"
    get "/admin/projects/#{Project.find_by!(name: 'Rejected only').id}"
    assert_select "a", text: "Review the waiting ship", count: 0
  end
end
