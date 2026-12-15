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
  def picture_row_names = css_select(".ov-row").select { |row| row.css(".project-pic").any? }.map { |row| row.css(".ov-name").first.text.squish }

  test "the projects page shows the screenshot on the project that has one and nothing on the others" do
    get projects_path
    assert_response :success
    assert_equal 1, pictures.size
    img = pictures.first
    assert_equal ship_image_path(@ship, 1, size: "thumb"), img["src"]
    assert_equal "", img["alt"]
    assert_equal %w[lazy async], [ img["loading"], img["decoding"] ]
    assert_predicate img["width"], :present?
    assert_predicate img["height"], :present?
    assert_select ".ov-list--pics", minimum: 1
    assert_equal [ "Space Farm" ], picture_row_names
  end

  test "the picture is a click shortcut to the project, not a second link: aria-hidden, out of the tab order, and never inside the radio's label" do
    get projects_path
    link = css_select("a.project-pic").first
    assert link, "the picture is a link"
    assert_equal edit_project_path(@with), link["href"]
    assert_equal "true", link["aria-hidden"]
    assert_equal "-1", link["tabindex"]
    assert_empty css_select("label a.project-pic, label .project-pic"), "a tap on the picture must never reach the radio"
    assert_empty css_select("label.ov-pick img")
  end

  test "with no pictures at all the pages carry none of it: no tile, no reserved column" do
    ShipImage.delete_all
    get projects_path
    assert_response :success
    assert_select ".project-pic", 0
    assert_select ".ov-list--pics", 0
  end

  test "the edit page shows the picture beside the name, or nothing when there is none" do
    get edit_project_path(@with)
    assert_select ".edit-head .project-pic--md img", 1
    get edit_project_path(@without)
    assert_select ".project-pic", 0
  end

  test "the new project page has no pictures" do
    get new_project_path
    assert_select ".project-pic", 0
  end

  test "the overview costs the same number of queries for one project with a picture as for several" do
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get projects_path }
      queries
    end
    get projects_path # warm the session and caches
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
    get projects_path
    assert_select "img[src='#{crescent_screenshot_path(imported.id)}']", 1
    delete logout_path
    other = users(:new_user)
    other.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    sign_in_as other
    get crescent_screenshot_path(imported.id)
    assert_response :not_found
  end
end
