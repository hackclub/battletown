require "test_helper"
require_relative "../../support/ships_test_support"

class Projects::SaveDetailsTest < ActiveSupport::TestCase
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @project = make_project(@user)
  end

  def save(attributes = {}, **args) = Projects::SaveDetails.call(project: @project, user: @user, attributes: attributes, **args)

  test "the details are saved and only the allowed ones" do
    result = save({ name: "Moon Farm", kind: "tool", idea: "Cows", repo_url: "https://github.com/octo/cat", demo_url: "https://cat.example", status: "archived", active: false, guide_key: "sd" })
    assert result.ok?
    @project.reload
    assert_equal [ "Moon Farm", "tool", "Cows", "https://github.com/octo/cat", "https://cat.example", "active", nil ], @project.values_at(:name, :kind, :idea, :repo_url, :demo_url, :status, :guide_key)
    assert @project.active?
  end

  test "ticked names are linked, unticked ones are unlinked and remembered as declined" do
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "old-one", link_method: "manual")
    suggestion = @project.link_suggestions.create!(hackatime_project: "new-one")
    result = save({}, hackatime_names: [ "space-farm", "new-one" ])
    assert result.ok?
    assert_equal [ [ "new-one" ], [ "old-one" ] ], [ result.added, result.removed ]
    assert_equal [ "space-farm", "new-one" ], @project.hackatime_project_names
    assert @project.link_suggestions.find_by!(hackatime_project: "old-one").declined?
    assert suggestion.reload.accepted?, "choosing a name answers a pending question about it"
  end

  test "with shown_names only a shown, unticked link is unlinked: one the form never listed is left alone" do
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "late", link_method: "manual")
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "gone", link_method: "manual")
    result = save({}, hackatime_names: [ "space-farm" ], shown_names: [ "space-farm", "gone" ])
    assert result.ok?
    assert_equal [ "gone" ], result.removed
    assert_equal [ "space-farm", "late" ], @project.hackatime_project_names
    assert_nil @project.link_suggestions.find_by(hackatime_project: "late")
    assert @project.link_suggestions.find_by!(hackatime_project: "gone").declined?
    assert_equal [], save({}, hackatime_names: [], shown_names: []).removed, "a form that listed nothing removes nothing"
  end

  test "no list means no link is ever removed, and typed names only add" do
    assert save({ name: "Renamed" }).ok?
    assert_equal [ "space-farm" ], @project.hackatime_project_names
    assert save({}, add_names: [ "typed" ]).ok?
    assert_equal [ "space-farm", "typed" ], @project.hackatime_project_names
  end

  test "an empty list unlinks everything, on purpose" do
    assert save({}, hackatime_names: []).ok?
    assert_equal [], @project.hackatime_project_names
  end

  test "bad details save nothing, the links included" do
    result = save({ name: "x" * 61, repo_url: "https://gitlab.com/a/b" }, hackatime_names: [ "space-farm", "fresh" ])
    assert_not result.ok?
    assert result.project.errors[:name].any? && result.project.errors[:repo_url].any?
    assert_equal [ "Space Farm", [ "space-farm" ] ], [ @project.reload.name, @project.hackatime_project_names ]
  end

  test "a name linked to another of their projects fails the whole save, details and unlinks included" do
    make_project(@user, name: "Other", hackatime: "taken")
    @project.hackatime_links.create!(user_id: @user.id, hackatime_project: "second", link_method: "manual")
    result = save({ name: "Renamed" }, hackatime_names: [ "space-farm", "taken" ])
    assert_not result.ok?
    assert_match(/taken is already linked to Other/, result.project.errors.full_messages.to_sentence)
    @project.reload
    assert_equal [ "Space Farm", [ "space-farm", "second" ] ], [ @project.name, @project.hackatime_project_names ], "the unlink of 'second' was rolled back too"
    assert_nil @project.link_suggestions.find_by(hackatime_project: "second")
  end

  test "it joins an outer transaction without poisoning it" do
    Project.transaction do
      assert_not save({}, hackatime_names: [ "space-farm", "x" * 121 ]).ok?
      assert save({ name: "Inside" }).ok?
    end
    assert_equal "Inside", @project.reload.name
  end

  test "at most twenty Hackatime projects on one project" do
    names = (1..(HackatimeLink::MAX_PER_PROJECT + 1)).map { |i| "n#{i}" }
    assert_not save({}, hackatime_names: names).ok?
    assert_equal [ "space-farm" ], @project.hackatime_project_names
  end
end
