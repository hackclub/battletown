require "test_helper"
require_relative "../../support/ships_test_support"

# ShipImages::Plan with the R2 option: stage! puts before the ship's transaction, commit! only writes rows, finish! cleans up what the save did not use.
class ShipImages::PlanR2Test < ActiveSupport::TestCase
  include ShipsTestSupport
  include R2StubHelper

  setup do
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    r2_fast_timeouts
  end

  def slot(bytes, name: "pic.png") = { file: upload_file(bytes, name: name) }

  def plan(params, options = {}) = ShipImages::Plan.build(params: params, **options)

  def save_ship(plan, ship: nil)
    Ships::Submit.call(project: @project, ship: ship, attributes: ship_attrs, submit: false, after_save: ->(saved) { plan.commit!(saved) })
  end

  def stored(ship) = ShipImage.where(ship_id: ship.id).order(:position).to_a

  def pending_keys = R2Deletion.pending.pluck(:object_key)

  test "flag off: stage! puts nothing, and the pictures go in the rows as before" do
    plan = plan("1" => slot(png_bytes(30, 20)))
    plan.stage!(actor: @user)
    ship = save_ship(plan)

    assert_not plan.errors?
    assert_equal 0, @r2.request_count
    assert_not_nil stored(ship).first.content
    assert_nil stored(ship).first.storage_key
  end

  test "flag on: stage! puts each picture once and commit! writes keyed rows without touching the network again" do
    plan = plan("1" => slot(png_bytes(30, 20)), "3" => slot(jpeg_bytes(50, 40), name: "b.jpg"))
    r2_flag_on { plan.stage! }
    assert_equal 2, @r2.requests_for(:put).size
    ship = nil
    assert_no_changes -> { @r2.request_count } do
      ship = save_ship(plan)
    end

    images = stored(ship)
    assert_equal [ 1, 3 ], images.map(&:position)
    assert(images.all? { |image| image.content.nil? && image.storage_key.present? && image.storage_content_type == "image/webp" })
    assert_equal images.map(&:storage_key).sort, @r2.keys
    assert_equal images.map(&:sha256).sort, @r2.objects.values.map { |object| Digest::SHA256.hexdigest(object[:body]) }.sort
    plan.finish!
    assert_empty pending_keys, "every staged object was used"
  end

  test "flag on: stage! failing puts nothing in the rows, adds one friendly message and releases what it already put" do
    plan = plan("1" => slot(png_bytes(30, 20)), "2" => slot(png_bytes(31, 20)))
    original = ImageStore.method(:put)
    calls = 0
    flaky = ->(**args) { (calls += 1) == 2 ? raise(ImageStore::Unavailable, :timeout) : original.call(**args) }

    stub_method(ImageStore, :put, flaky) { r2_flag_on { plan.stage!(actor: @user) } }

    assert_predicate plan, :errors?
    assert_equal [ "We couldn't save your screenshots just now, so nothing was saved. Please try again in a minute." ], plan.errors
    assert_equal @r2.keys, pending_keys
  end

  test "flag on and R2 not configured: stage! refuses and says so, with the error code only for staff" do
    ENV.delete("R2_BUCKET")
    ImageStore.reset!
    plan = plan("1" => slot(png_bytes(30, 20)))
    staff = users(:onboarded)
    staff.define_singleton_method(:admin?) { true }

    r2_flag_on { plan.stage!(actor: staff) }

    assert_equal [ ImageStore::Friendly::NOT_CONFIGURED_FOR_STAFF ], plan.errors
    assert_equal 0, @r2.request_count
  end

  test "finish! enqueues the objects of a plan whose ship was never saved" do
    plan = plan("1" => slot(png_bytes(30, 20)))
    r2_flag_on { plan.stage! }

    plan.finish!

    assert_equal @r2.keys, pending_keys
    ImageStore::Deletions.drain
    assert_empty @r2.keys
  end

  test "commit! without stage! is fine with the flag off and a bug with it on" do
    ship = submit_ship(@project, submit: false)
    assert_nothing_raised { plan("1" => slot(png_bytes(30, 20))).commit!(ship) }

    r2_flag_on do
      error = assert_raises(RuntimeError) { plan("2" => slot(png_bytes(31, 20))).commit!(ship) }
      assert_match(/stage! must run before commit!/, error.message)
    end
  end

  test "a replacement and a removal queue the old objects only when the ship's transaction commits" do
    first = plan("1" => slot(png_bytes(30, 20)), "2" => slot(png_bytes(31, 20)))
    r2_flag_on { first.stage! }
    ship = save_ship(first)
    old = stored(ship).to_h { |image| [ image.position, image.storage_key ] }

    second = plan({ "1" => slot(png_bytes(40, 20)), "2" => { remove: "1" }, "3" => { remove: "1" } }, ship: ship)
    r2_flag_on { second.stage! }
    save_ship(second, ship: ship)

    assert_equal [ 1 ], stored(ship).map(&:position)
    assert_equal old.values.sort, pending_keys.sort
    assert_not_equal old[1], stored(ship).first.storage_key
  end
end
