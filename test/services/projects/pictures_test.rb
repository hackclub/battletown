require "test_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/ship_images_helper"

# Projects::Pictures: the one rule for "this project's picture" (see the module's comment). It reads positions only, never the bytes.
class Projects::PicturesTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include ShipImagesHelper

  setup do
    @user = users(:onboarded)
    @user.projects.destroy_all
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    @base = submit_ship(@project) # a submitted ship to copy the rest from
    Flipper.enable(:ship_screenshots)
  end

  teardown { Flipper.disable(:ship_screenshots) }

  def add_ship(status:, created_at: Time.current)
    Ship.new(@base.attributes.except("id").merge("status" => status, "created_at" => created_at, "reviewed_at" => (Time.current unless status == "submitted"),
                                                  "approved_seconds" => (@base.coded_seconds if status == "approved"), "rejection_reason" => ("Not yet" if %w[rejected].include?(status)))).tap { |ship| ship.save!(validate: false) }
  end

  def add_image(ship, position: 1, staff_added: false)
    bytes = webp_bytes(20 + position, 10)
    ShipImage.create!(ship: ship, user: @user, position: position, content: bytes, byte_size: bytes.bytesize, width: 20, height: 10, sha256: Digest::SHA256.hexdigest(bytes), staff_added: staff_added)
  end

  def routes = Rails.application.routes.url_helpers
  def ship_image_path(*args) = routes.ship_image_path(*args)
  def crescent_screenshot_path(*args) = routes.crescent_screenshot_path(*args)

  def picture(project = @project) = Projects::Pictures.for(Project.where(id: project.id).includes(:imported_ship).to_a)[project.id]

  test "a project with no screenshot anywhere has no picture" do
    assert_nil picture
  end

  test "the newest ship that has a screenshot wins, and its first screenshot is used" do
    old_ship = add_ship(status: "approved", created_at: 3.days.ago)
    newer = add_ship(status: "approved", created_at: 1.day.ago)
    add_image(old_ship)
    add_image(newer, position: 2)
    add_image(newer, position: 3)
    assert_equal ship_image_path(newer.id, 2, size: "thumb"), picture.path
  end

  test "a newer ship without a screenshot does not hide an older one's" do
    older = add_ship(status: "approved", created_at: 3.days.ago)
    add_ship(status: "approved", created_at: 1.day.ago)
    add_image(older)
    assert_equal ship_image_path(older.id, 1, size: "thumb"), picture.path
  end

  test "rejected and withdrawn ships are skipped, staff additions are never used" do
    rejected = add_ship(status: "rejected", created_at: 1.hour.ago)
    withdrawn = add_ship(status: "withdrawn", created_at: 1.hour.ago)
    add_image(rejected)
    add_image(withdrawn)
    add_image(@base, staff_added: true)
    assert_nil picture
    add_image(@base, position: 2)
    assert_equal ship_image_path(@base.id, 2, size: "thumb"), picture.path
  end

  test "with the screenshot flag off ship pictures are not offered" do
    add_image(@base)
    Flipper.disable(:ship_screenshots)
    assert_nil picture
  end

  test "the imported ship's screenshot is the fallback, and a ship's own screenshot beats it" do
    imported = ImportedShip.create!(user: @user, ysws: "crescent", record_id: "recPic1", title: "From Crescent", description: "words", project: @project, screenshot: webp_bytes)
    assert_equal crescent_screenshot_path(imported.id), picture.path
    add_image(@base)
    assert_equal ship_image_path(@base.id, 1, size: "thumb"), picture.path
  end

  test "an imported ship without a screenshot gives none" do
    ImportedShip.create!(user: @user, ysws: "crescent", record_id: "recPic2", title: "From Crescent", description: "words", project: @project)
    assert_nil picture
  end

  test "a whole list costs a fixed number of queries and loads no bytes" do
    others = Array.new(4) { |i| make_project(@user, name: "Other #{i}", hackatime: "other-#{i}") }
    projects = [ @project, *others ]
    add_image(@base)
    loaded = Project.where(id: projects.map(&:id)).includes(:imported_ship).to_a
    queries = []
    counter = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { Projects::Pictures.for(loaded) }
    assert_operator queries.size, :<=, 2, queries.join("\n")
    assert_no_match(/"content"/, queries.join)
  end
end
