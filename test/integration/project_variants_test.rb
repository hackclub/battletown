require "test_helper"
require_relative "../support/admin_sign_in"

# The projects rework's version switch (app/controllers/concerns/project_variants.rb): players always get the defaults, an admin can pick.
class ProjectVariantsTest < ActionDispatch::IntegrationTest
  include AdminSignIn

  setup do
    @user = users(:onboarded)
    @project = Project.create!(user: @user, name: "Space Farm", kind: "game")
  end

  def variant_of(slot) = response.body[/<!-- #{slot} variant ([abc]) -->/, 1]

  test "the defaults are one constant, and a player always gets them, whatever the address or cookie says" do
    assert_equal({ overview: "a", edit: "a", entry: "a" }, ProjectVariants::DEFAULTS)
    sign_in_as @user
    get projects_path(overview: "c")
    assert_equal ProjectVariants::DEFAULTS[:overview], variant_of("overview")
    assert_nil cookies[:project_variant_overview]
    assert_select ".variant-bar", 0
    get edit_project_path(@project, edit: "b")
    assert_equal "a", variant_of("edit")
    get dashboard_path(entry: "c")
    assert_equal "a", variant_of("entry")
  end

  test "an admin picks a version with the parameter, which sticks in a cookie for that slot only" do
    as_admin(@user)
    get projects_path(overview: "b")
    assert_equal "b", variant_of("overview")
    get projects_path
    assert_equal "b", variant_of("overview"), "the cookie keeps it"
    get edit_project_path(@project, edit: "c")
    assert_equal "c", variant_of("edit")
    get edit_project_path(@project)
    assert_equal "c", variant_of("edit")
    get projects_path
    assert_equal "b", variant_of("overview"), "each slot has its own cookie"
    get dashboard_path(entry: "b")
    assert_equal "b", variant_of("entry")
  end

  test "values other than a, b or c are ignored" do
    as_admin(@user)
    get projects_path(overview: "z")
    assert_equal "a", variant_of("overview")
    get projects_path(overview: "c")
    get projects_path(overview: "A; drop")
    assert_equal "c", variant_of("overview"), "a bad value leaves the earlier choice alone"
  end

  test "the admin sees the bar on the projects pages and on the dashboard (collapsed there), with every version a link to this page" do
    as_admin(@user)
    get projects_path
    assert_select "details.variant-bar[open]", 0, "closed on every page"
    assert_select "body > details.variant-bar:last-child", 1, "the very last thing in the document, after the footer"
    assert_select ".variant-bar a[href=?]", "/projects?overview=b"
    assert_select ".variant-bar a[href=?]", "/projects?edit=c"
    assert_select ".variant-bar a[href=?]", "/projects?entry=a"
    assert_select ".variant-bar a[aria-current=true]", 3
    get dashboard_path
    assert_select "details.variant-bar"
    assert_select "details.variant-bar[open]", 0
    get new_project_path
    assert_select "details.variant-bar[open]", 0
  end
end
