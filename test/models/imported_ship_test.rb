require "test_helper"
require_relative "../support/ysws_import_helper"

class ImportedShipTest < ActiveSupport::TestCase
  include YswsImportHelper

  setup { @user = users(:new_user) }

  def attach(*ships, user: @user, projects: true)
    YswsImport::Importer.attach!(user: user, program: crescent, ships: ships, source: YswsImport::Fake.new, projects: projects)
  end

  test "a ship becomes an inactive project named from it, with usable links kept" do
    attach(crescent_ship("rec1"))
    project = @user.imported_ships.sole.project
    assert_equal "Pixel Garden", project.name
    assert_not project.active?
    assert_equal "https://github.com/mira-k/pixel-garden", project.repo_url
    assert_equal "https://pixel.example.com", project.demo_url
  end

  test "links that fail the normal validations are left blank" do
    attach(crescent_ship("rec1", code_url: "https://example.com/not-a-repo", playable_url: "http://insecure.example.com"))
    project = @user.imported_ships.sole.project
    assert_nil project.repo_url
    assert_nil project.demo_url
  end

  test "picking makes that project the active one, and only once" do
    attach(crescent_ship("rec1", title: "One", day: Date.new(2026, 11, 1)), crescent_ship("rec2", title: "Two", day: Date.new(2026, 11, 2)))
    assert_equal 0, @user.projects.where(active: true).count
    ship = @user.imported_ships.find_by!(title: "One")
    ship.pick!
    ship.pick!
    assert_equal [ "One" ], @user.projects.where(active: true).map(&:name)
    assert ship.reload.picked?
  end

  test "importing again makes no second project, and a ship another account holds is left alone" do
    attach(crescent_ship("rec1"))
    result = attach(crescent_ship("rec1"))
    assert_equal 1, @user.projects.count
    assert_equal 1, result.existing
    other = attach(crescent_ship("rec1"), user: users(:onboarded))
    assert_equal 1, other.taken
    assert_equal 0, users(:onboarded).projects.count
  end

  test "an import never leaves ships out for lack of room: every ship becomes a project, past ten" do
    ships = (1..14).map { |i| crescent_ship("rec#{i}", title: "P#{i}", day: Date.new(2026, 11, i)) }
    result = attach(*ships)
    assert_equal 14, result.created
    assert_equal 14, @user.projects.count
    assert_equal 14, @user.imported_ships.where.not(project_id: nil).count
  end

  test "with projects: false the ships are stored and no project is made" do
    attach(crescent_ship("rec1"), projects: false)
    assert_equal 1, @user.imported_ships.count
    assert_equal 0, @user.projects.count
  end
end
