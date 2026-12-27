require "test_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/ship_images_helper"
require_relative "../../support/features_helper"

# The "is this a new screenshot?" check compares the primary picture (first of the staff view) of this ship with the earlier ship's primary.
class Ships::ReviewContextScreenshotCompareTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include ShipImagesHelper
  include FeaturesHelper

  setup do
    @user = users(:onboarded)
    project = make_project(@user)
    code(@user, Date.new(2026, 11, 9), HOUR)
    @earlier = submit_ship(project)
    @earlier.update_columns(submitted_at: 2.days.ago)
    @ship = submit_ship(project)
    @old = add_image(@earlier, 1, [ 200, 40, 40 ])
  end

  def add_image(ship, position, color, staff_position: nil)
    processed = ShipImages::Processor.call(upload_file(png_bytes(30, 20, color)))
    ShipImage.create!(ship: ship, user: @user, position: position, staff_position: staff_position, content: processed.content, width: processed.width,
                      height: processed.height, byte_size: processed.byte_size, sha256: processed.sha256, alt: "x")
  end

  def compare = with_feature(:ship_screenshots) { Ships::ReviewContext.new(@ship.reload).screenshot_compare }

  test "the same primary picture as the earlier ship is the same" do
    add_image(@ship, 1, [ 200, 40, 40 ])

    assert compare[:same]
  end

  test "a reviewer's new primary counts as new even though the player's old picture stays second" do
    kept = add_image(@ship, 1, [ 200, 40, 40 ])
    fresh = add_image(@ship, 2, [ 10, 200, 10 ], staff_position: 1)
    kept.update_columns(staff_position: 2)

    result = compare
    assert_equal [ fresh.id, kept.id ], @ship.reload.staff_images.map(&:id)
    assert_not result[:same]
    assert_equal @earlier, result[:ship]
  end

  test "a primary that is the old picture is still the same when a new one sits second" do
    add_image(@ship, 1, [ 200, 40, 40 ])
    add_image(@ship, 2, [ 10, 200, 10 ])

    assert compare[:same]
  end

  test "a draft with no staff edits compares its first picture, in the player's order" do
    @ship.update_columns(status: "draft", submitted_at: nil)
    add_image(@ship, 1, [ 10, 200, 10 ])
    add_image(@ship, 2, [ 200, 40, 40 ])

    assert_not compare[:same]
    ShipImage.where(ship_id: @ship.id, position: 1).update_all(position: 3)
    ShipImage.where(ship_id: @ship.id, position: 2).update_all(position: 1)

    assert compare[:same]
  end
end
