require "test_helper"
require_relative "../../support/r2_rows_helper"

class ImageStoreSweepTest < ActiveSupport::TestCase
  include R2RowsHelper

  setup { r2_fast_timeouts }

  def key(kind = :boss) = ImageStore::Keys.generate(kind)

  # The listing page size of the client, made small for the block so a handful of objects span several pages.
  def with_list_page(size)
    ImageStore::Client.send(:remove_const, :LIST_PAGE)
    ImageStore::Client.const_set(:LIST_PAGE, size)
    yield
  ensure
    ImageStore::Client.send(:remove_const, :LIST_PAGE)
    ImageStore::Client.const_set(:LIST_PAGE, 1000)
  end

  # An object of the given age with nothing pointing at it.
  def stray(age: 2.days, kind: :boss)
    key(kind).tap { |name| @r2.put_directly(name, r2_webp(rand(1..250)), last_modified: Time.current - age) }
  end

  test "a dry run counts what it finds and deletes nothing" do
    referenced = both_row(ImageStore::Slots::BOSS, 1)
    @r2.put_directly(referenced.key, referenced.bytes, last_modified: 3.days.ago)
    pending = stray
    ImageStore::Deletions.enqueue([ pending ])
    young = stray(age: 2.hours)
    orphan = stray
    @r2.put_directly("images/boss/not-a-uuid.webp", "x", last_modified: 3.days.ago)
    @r2.put_directly("_check/probe.txt", "x", last_modified: 3.days.ago)
    @r2.put_directly("elsewhere/file.webp", "x", last_modified: 3.days.ago)
    keys_before = @r2.keys

    result = ImageStore::Sweep.call

    assert_equal [ false, 5, 1, 1, 1, 1, 1 ], [ result.applied, result.listed, result.young, result.unrecognised, result.referenced, result.pending, result.orphans ]
    assert_equal [ 0, 0, false ], [ result.deleted, result.failed, result.braked ]
    assert_equal keys_before, @r2.keys
    assert_includes @r2.keys, young
    assert_includes @r2.keys, orphan
  end

  test "apply deletes only the old unreferenced, unpending keys, and a second run finds nothing" do
    referenced = both_row(ImageStore::Slots::SHOP, 2)
    @r2.put_directly(referenced.key, referenced.bytes, last_modified: 3.days.ago)
    pending = stray
    ImageStore::Deletions.enqueue([ pending ])
    young = stray(age: 2.hours)
    orphans = [ stray, stray(kind: :ship) ]
    other = "images/boss/not-a-uuid.webp"
    @r2.put_directly(other, "x", last_modified: 3.days.ago)

    result = ImageStore::Sweep.call(apply: true)

    assert_equal [ 2, 2, 0 ], [ result.orphans, result.deleted, result.failed ]
    assert_equal ([ referenced.key, pending, young, other ]).sort, @r2.keys
    assert_equal 0, ImageStore::Sweep.call(apply: true).orphans
  end

  test "an object a day old is an orphan, and one a minute under a day is not" do
    just_over = stray(age: 24.hours + 1.minute)
    just_under = stray(age: 24.hours - 1.minute)

    result = ImageStore::Sweep.call

    assert_equal [ 1, 1 ], [ result.orphans, result.young ]
    assert_not_equal just_over, just_under
  end

  test "the minimum age cannot be lowered below a day" do
    stray(age: 3.hours)

    assert_equal 0, ImageStore::Sweep.call(min_age_hours: 0).orphans
  end

  test "only images/ is listed: _check/ and other prefixes are never asked for" do
    @r2.put_directly("_check/a.txt", "x", last_modified: 3.days.ago)
    ImageStore::Sweep.call

    assert_equal [ "images/" ], @r2.requests_for(:get).map { |request| request.query["prefix"] }.uniq.map { |prefix| prefix.is_a?(Array) ? prefix.first : prefix }
  end

  test "it lists across pages" do
    5.times { stray }

    result = with_list_page(3) { ImageStore::Sweep.call }

    assert_equal [ 5, 5 ], [ result.listed, result.orphans ]
    assert_equal 2, @r2.requests_for(:get).size
  end

  test "LIMIT_PAGES caps the listing" do
    6.times { stray }

    assert_equal 2, with_list_page(2) { ImageStore::Sweep.call(max_pages: 1) }.listed
  end

  test "the safety brake: more than max(25, 10%) orphans deletes nothing, FORCE overrides" do
    26.times { stray }

    braked = ImageStore::Sweep.call(apply: true)
    assert_equal [ 26, 0, true ], [ braked.orphans, braked.deleted, braked.braked ]
    assert_equal 26, @r2.keys.size

    forced = ImageStore::Sweep.call(apply: true, force: true)
    assert_equal [ 26, false ], [ forced.deleted, forced.braked ]
    assert_empty @r2.keys
  end

  test "up to 25 orphans are deleted without the brake, even when they are most of a small bucket" do
    25.times { stray }

    assert_equal 25, ImageStore::Sweep.call(apply: true).deleted
  end

  test "the database is asked again before each delete: a deletion that appeared mid-run spares its object" do
    spared = stray
    doomed = stray
    classify = ImageStore::Sweep.method(:classify)
    late = lambda do |keys, tally|
      classify.call(keys, tally).tap { ImageStore::Deletions.enqueue([ spared ]) } # appears after the listing was classified
    end

    result = nil
    stub_method(ImageStore::Sweep, :classify, late) { result = ImageStore::Sweep.call(apply: true) }

    assert_equal 1, result.deleted
    assert_equal [ spared ], @r2.keys
    assert_not_includes @r2.keys, doomed
  end

  test "a failing delete counts failed and the others still go" do
    2.times { stray }
    @r2.fail(:delete, status: 500, times: 3) # all three tries of the first object

    result = ImageStore::Sweep.call(apply: true)

    assert_equal [ 1, 1 ], [ result.deleted, result.failed ]
    assert_equal 1, @r2.keys.size
  end

  test "an R2 listing failure raises an ImageStore error (the task prints the code)" do
    @r2.fail_all(:get, status: 503)

    assert_raises(ImageStore::Unavailable) { ImageStore::Sweep.call }
  end
end
