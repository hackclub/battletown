require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"
require_relative "../support/ship_images_helper"

# The pictures players already submitted, shown on the projects pages (Projects::Pictures): where they appear, that a project with none draws nothing at all,
# and that the page does not cost a query per project.
class ProjectPicturesTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport
  include ShipImagesHelper

  setup do
    @user = users(:onboarded)
    @user.projects.destroy_all
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    Flipper.enable(:ship_screenshots)
    @with = make_project(@user, name: "Space Farm", hackatime: "space-farm")
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    @ship = submit_ship(@with)
    bytes = webp_bytes
    @image = ShipImage.create!(ship: @ship, user: @user, position: 1, content: bytes, byte_size: bytes.bytesize, width: 20, height: 10, sha256: Digest::SHA256.hexdigest(bytes))
    @without = make_project(@user, name: "Weather Bot", hackatime: nil)
    @third = make_project(@user, name: "Pixel Dungeon", hackatime: nil)
    as_admin(@user)
  end

  teardown { Flipper.disable(:ship_screenshots) }

  def pictures = css_select(".project-pic img")
  def picture_row_names = css_select(".ov-row, .ov-item").select { |row| row.css(".project-pic").any? }.map { |row| row.css(".ov-name").first.text.squish }

  test "each overview version shows the screenshot on the project that has one and nothing on the others" do
    %w[a b c].each do |variant|
      get projects_path(overview: variant)
      assert_response :success
      assert_equal 1, pictures.size, variant
      img = pictures.first
      assert_equal ship_image_path(@ship, 1, size: "thumb"), img["src"]
      assert_equal "", img["alt"]
      assert_equal %w[lazy async], [ img["loading"], img["decoding"] ]
      assert_predicate img["width"], :present?
      assert_predicate img["height"], :present?
      assert_select ".ov-list--pics", minimum: 1 unless variant == "a" # version a: the active project's picture is in its card; its other rows have none
    end
  end

  test "the picture is a click shortcut to the project, not a second link: aria-hidden, out of the tab order, and never inside the radio's label" do
    %w[a b].each do |variant|
      get projects_path(overview: variant)
      link = css_select("a.project-pic").first
      assert link, "version #{variant}: the picture is a link"
      assert_equal edit_project_path(@with), link["href"], variant
      assert_equal "true", link["aria-hidden"], variant
      assert_equal "-1", link["tabindex"], variant
      assert_empty css_select("label a.project-pic, label .project-pic"), "version #{variant}: a tap on the picture must never reach the radio"
      assert_empty css_select("label.ov-pick img"), variant
    end
    get projects_path(overview: "c")
    assert_empty css_select("a.project-pic"), "version c: the summary itself is the click target (it toggles the row), so no link is added"
  end

  test "version a puts the larger picture in the active project's card and a small one on a row" do
    get projects_path(overview: "a")
    assert_select ".ov-active--pic .project-pic--lg img"
    @with.make_active!
    @without.update!(active: false)
    Ship.where(id: @ship.id).update_all(project_id: @third.id)
    get projects_path(overview: "a")
    assert_select ".ov-active .project-pic", 0
    assert_select ".ov-row .project-pic--sm img", 1
  end

  test "with no pictures at all the pages carry none of it: no tile, no reserved column" do
    ShipImage.delete_all
    %w[a b c].each do |variant|
      get projects_path(overview: variant)
      assert_response :success
      assert_select ".project-pic", 0
      assert_select ".ov-list--pics", 0
      assert_select ".ov-active--pic", 0
    end
  end

  test "the edit pages show the picture beside the name, or nothing when there is none" do
    %w[a b c].each do |variant|
      get edit_project_path(@with, edit: variant)
      assert_select ".edit-head .project-pic--md img", 1, variant
      get edit_project_path(@without, edit: variant)
      assert_select ".project-pic", 0, variant
    end
  end

  test "an archived project's picture shows in the archived list" do
    @with.archive!
    get projects_path(overview: "b")
    assert_select ".ov-archived .ov-row .project-pic img", 1
  end

  test "the new project page has no pictures" do
    get new_project_path
    assert_select ".project-pic", 0
  end

  test "the overview costs the same number of queries for one project with a picture as for several" do
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get projects_path(overview: "b") }
      queries
    end
    get projects_path(overview: "b") # warm the session and caches
    before = count.call
    4.times { |i| make_project(@user, name: "More #{i}", hackatime: nil) }
    assert_equal before, count.call, "the pictures must not cost a query per project"
  end

  test "someone else's screenshot route is a plain 404, the owner's serves the bytes" do
    get ship_image_path(@ship, 1)
    assert_response :success
    assert_equal "image/webp", response.media_type
    delete logout_path
    other = users(:new_user)
    other.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    sign_in_as other
    get ship_image_path(@ship, 1)
    assert_response :not_found
  end

  test "an imported ship's screenshot is served to its owner only" do
    imported = ImportedShip.create!(user: @user, ysws: "crescent", record_id: "recPicRoute", title: "From Crescent", description: "words", project: @third, screenshot: webp_bytes)
    get crescent_screenshot_path(imported.id)
    assert_response :success
    get projects_path(overview: "b")
    assert_select "img[src='#{crescent_screenshot_path(imported.id)}']", 1
    delete logout_path
    other = users(:new_user)
    other.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    sign_in_as other
    get crescent_screenshot_path(imported.id)
    assert_response :not_found
  end
end
