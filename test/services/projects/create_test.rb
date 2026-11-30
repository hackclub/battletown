require "test_helper"
require_relative "../../support/ships_test_support"

class Projects::CreateTest < ActiveSupport::TestCase
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @user.projects.destroy_all
  end

  def create(**args) = Projects::Create.call(user: @user, attributes: { name: "Space Farm" }, **args)

  test "a name alone makes an undecided, active project with nothing else" do
    result = create
    assert result.ok?
    project = result.project.reload
    assert_equal [ "Space Farm", "undecided", nil, nil, nil, true ], project.values_at(:name, :kind, :idea, :repo_url, :demo_url, :active)
  end

  test "the Hackatime projects are linked by hand in the same save" do
    result = create(hackatime_names: [ " space-farm ", "space-farm-api", "space-farm" ])
    assert result.ok?
    assert_equal [ "space-farm", "space-farm-api" ], result.project.hackatime_project_names
    assert_equal [ "manual" ], result.project.hackatime_links.pluck(:link_method).uniq
  end

  test "the other fields are still taken when an older client sends them, and still checked" do
    old = create(attributes: { name: "Old way", kind: "game", repo_url: "https://github.com/octo/cat" })
    assert old.ok?
    assert_equal [ "game", "https://github.com/octo/cat" ], old.project.reload.values_at(:kind, :repo_url)
    result = create(attributes: { name: "Bad", kind: "spaceship" })
    assert_not result.ok?
    assert result.project.errors[:kind].any?
  end

  test "a bad name or a bad link saves nothing: no project, no link" do
    other = make_project(@user, name: "Other", hackatime: "taken")
    assert_no_difference [ "Project.count", "HackatimeLink.count" ] do
      assert_not create(attributes: { name: "" }, hackatime_names: [ "fresh" ]).ok?
      result = create(hackatime_names: [ "fresh", "taken" ])
      assert_not result.ok?
      assert_includes result.project.errors.full_messages.to_sentence, "taken is already linked to #{other.name}"
      assert_not create(hackatime_names: [ "bad<name>" ]).ok?
    end
  end

  test "require_link wants at least one name" do
    result = create(require_link: true)
    assert_not result.ok?
    assert_match(/Pick a Hackatime project/, result.project.errors.full_messages.to_sentence)
    assert create(require_link: true, hackatime_names: [ "space-farm" ]).ok?
  end

  test "the project limit holds" do
    Project::MAX_PER_USER.times { |i| Project.create!(user: @user, name: "P#{i}") }
    result = create
    assert_not result.ok?
    assert_match(/up to 10 projects/, result.project.errors.full_messages.to_sentence)
  end

  test "a second project does not take the active flag" do
    first = create.project
    second = create(attributes: { name: "Second" }).project
    assert first.reload.active?
    assert_not second.reload.active?
  end

  test "more Hackatime projects than a project can have is refused and saves nothing" do
    names = (1..(HackatimeLink::MAX_PER_PROJECT + 1)).map { |i| "n#{i}" }
    assert_no_difference [ "Project.count", "HackatimeLink.count" ] do
      result = create(hackatime_names: names)
      assert_not result.ok?
      assert_includes result.project.errors.full_messages.to_sentence, "up to #{HackatimeLink::MAX_PER_PROJECT} Hackatime projects"
    end
    assert create(hackatime_names: names.first(HackatimeLink::MAX_PER_PROJECT)).ok?
  end
end
