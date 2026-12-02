require "test_helper"
require_relative "../support/bosses_helper"

# A picture in the boss library (see BossImage and Bosses::ArtConfig): stored like a shop item's, without its bytes in any list query.
class BossImageTest < ActiveSupport::TestCase
  include BossesHelper

  def processed(bytes = png_bytes(64, 32)) = ShipImages::Processor.call(upload_file(bytes), config: Bosses::ArtConfig.current)

  # A PNG whose right half is fully transparent.
  def cutout_png(width = 40, height = 20)
    colour = solid(width, height, [ 200, 40, 40 ])
    opaque_left = Vips::Image.black(width / 2, height).new_from_image([ 255 ]).embed(0, 0, width, height, extend: :black)
    colour.bandjoin(opaque_left.cast(:uchar)).pngsave_buffer
  end

  def db_refuses(&block) = assert_raises(ActiveRecord::StatementInvalid) { BossImage.transaction(requires_new: true, &block) }

  def build(picture = processed, **attrs)
    BossImage.new(attrs).tap { |image| image.attach(picture) }
  end

  test "the config comes from game.yml and answers what the Processor asks" do
    config = Bosses::ArtConfig.current
    assert_equal [ 5_000_000, 16, 1600, 85 ], [ config.max_upload_bytes, config.max_megapixels, config.max_edge_px, config.webp_quality ]
    assert_equal [ 5, 60 ], [ config.max_files_per_upload, config.max_library_images ]
    assert_equal 16_000_000, config.max_pixels
    assert_equal "picture", config.picture_noun
  end

  test "the largest request holds a full upload of pictures plus a megabyte for the form" do
    config = Bosses::ArtConfig.current
    assert_equal (5 * 5_000_000) + 1.megabyte, config.max_request_bytes
    assert_equal (3 * 1_000_000) + 1.megabyte, config.with(max_files_per_upload: 3, max_upload_bytes: 1_000_000).max_request_bytes
  end

  test "the config refuses a value that is not a positive number or is past the database's ceiling" do
    good = { max_upload_bytes: 5_000_000, max_megapixels: 16, max_edge_px: 1600, webp_quality: 85, max_files_per_upload: 5, max_library_images: 60 }
    assert_raises(ArgumentError) { Bosses::ArtConfig.from_hash(good.merge(max_edge_px: 0)) }
    assert_raises(ArgumentError) { Bosses::ArtConfig.from_hash(good.merge(max_upload_bytes: 5_000_001)) }
    assert_raises(ArgumentError) { Bosses::ArtConfig.from_hash(good.merge(webp_quality: 101)) }
    assert_raises(ArgumentError) { Bosses::ArtConfig.from_hash(good.merge(max_files_per_upload: 0)) }
    assert_raises(ArgumentError) { Bosses::ArtConfig.from_hash(good.merge(max_library_images: -1)) }
    assert_raises(KeyError) { Bosses::ArtConfig.from_hash(good.except(:webp_quality)) }
    assert_raises(KeyError) { Bosses::ArtConfig.from_hash(good.except(:max_files_per_upload)) }
  end

  test "an attached picture is stored with its size, hash and bytes, and is a WebP" do
    image = build.tap(&:save!)
    image = BossImage.find(image.id)
    assert_equal "RIFF", image.content.byteslice(0, 4)
    assert_equal "WEBP", image.content.byteslice(8, 4)
    assert_equal [ 64, 32 ], [ image.width, image.height ]
    assert_equal image.content.bytesize, image.byte_size
    assert_equal Digest::SHA256.hexdigest(image.content), image.sha256, "the stored hash is of the re-encoded bytes"
    assert_equal "image/webp", BossImage::CONTENT_TYPE
  end

  test "a picture is enabled at once and an empty description becomes the generic one, so an upload is one step" do
    image = build.tap(&:save!)
    assert_predicate image, :enabled?
    assert_equal "A boss", image.alt
    assert_equal "A boss", BossImage::DEFAULT_ALT
    assert_includes BossImage.eligible, image
  end

  test "a description is kept when given, squished, and at most 200 characters" do
    image = build(alt: "  A   tall\nboss in a red coat ")
    assert image.valid?
    assert_equal "A tall boss in a red coat", image.alt

    image.alt = "x" * 200
    assert image.valid?
    image.alt = "x" * 201
    assert_not image.valid?
  end

  test "a blank description never leaves a picture without one: editing it empty restores the generic text" do
    image = build(alt: "A purple blob").tap(&:save!)
    image.update!(alt: "   ")
    assert_equal "A boss", image.reload.alt
    image.update!(alt: nil)
    assert_equal "A boss", image.reload.alt
  end

  test "the picture can be disabled and enabled by staff, and only enabled ones are eligible for a new boss" do
    on = make_boss_image
    off = make_boss_image(enabled: false)
    assert_equal [ on ], BossImage.eligible.to_a
    off.update!(enabled: true)
    on.update!(enabled: false)
    assert_equal [ off ], BossImage.eligible.to_a
  end

  test "the same picture can only be in the library once" do
    build.save!
    again = build
    assert_not again.valid?
    assert_includes again.errors[:sha256], "is already in the library"
    assert_raises(ActiveRecord::RecordNotUnique) { BossImage.transaction(requires_new: true) { again.save!(validate: false) } }
    assert build(processed(png_bytes(64, 32, [ 9, 9, 200 ]))).valid?, "a different picture is fine"
  end

  test "the picture is a transparent cut-out: the alpha channel survives the re-encode and the store" do
    picture = processed(cutout_png)
    stored = Vips::Image.webpload_buffer(picture.content)
    assert_predicate stored, :has_alpha?
    assert_equal 255, stored.extract_band(3).getpoint(5, 5).first
    assert_equal 0, stored.extract_band(3).getpoint(35, 5).first

    image = build(picture).tap(&:save!)
    reloaded = Vips::Image.webpload_buffer(BossImage.content_for(image.id))
    assert_equal 0, reloaded.extract_band(3).getpoint(35, 5).first
  end

  test "lists leave the picture bytes out and reading them raises" do
    make_boss_image
    listed = BossImage.without_content.newest_first.to_a
    assert_equal 1, listed.size
    assert_raises(ActiveModel::MissingAttributeError) { listed.first.content }
    assert_no_match(/"content"/, BossImage.without_content.to_sql)
  end

  test "a list query never asks the database for the bytes" do
    make_boss_image
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/FROM "boss_images"/) }
    BossImage.without_content.eligible.newest_first.to_a
    BossImage.eligible.pluck(:id)
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_predicate statements, :any?
    statements.each { |sql| assert_no_match(/"boss_images"\."content"|SELECT "boss_images"\.\*/, sql) }
  end

  test "a row loaded without its bytes can still be edited and does not lose them" do
    image = make_boss_image
    listed = BossImage.without_content.find(image.id)
    listed.update!(alt: "Renamed", enabled: false)
    assert_equal "Renamed", BossImage.find(image.id).alt
    assert_predicate BossImage.content_for(image.id), :present?
  end

  test "content_for returns just the bytes, or nil" do
    image = make_boss_image
    assert_equal BossImage.find(image.id).content, BossImage.content_for(image.id)
    assert_nil BossImage.content_for(0)
  end

  test "in_use? is true once a boss has the picture" do
    image = make_boss_image
    assert_not image.in_use?
    make_boss(boss_image: image)
    assert_predicate image, :in_use?
  end

  test "the database refuses a lie about its size, a non-WebP, one past the ceiling and a bad hash" do
    good = processed
    base = { content: good.content, width: 1, height: 1, byte_size: good.byte_size, sha256: good.sha256, alt: "ok", enabled: true,
             created_at: Time.current, updated_at: Time.current }
    db_refuses { BossImage.insert_all!([ base.merge(byte_size: good.byte_size + 1) ]) }
    db_refuses { BossImage.insert_all!([ base.merge(content: png_bytes, byte_size: png_bytes.bytesize) ]) }
    db_refuses { BossImage.insert_all!([ base.merge(sha256: "xyz") ]) }
    db_refuses { BossImage.insert_all!([ base.merge(width: 0) ]) }
    db_refuses do
      big = "RIFF".b + "\0\0\0\0".b + "WEBP".b + ("a".b * 5_000_000)
      BossImage.insert_all!([ base.merge(content: big, byte_size: big.bytesize) ])
    end
    assert_difference("BossImage.count", 1) { BossImage.insert_all!([ base ]) }
  end

  test "the database refuses a description over 200 characters, and a picture in the pool without one" do
    image = make_boss_image
    db_refuses { image.update_columns(alt: "x" * 201) }
    db_refuses { image.update_columns(alt: nil, enabled: true) }
    db_refuses { image.update_columns(alt: "   ", enabled: true) }
    assert_nothing_raised { image.update_columns(alt: nil, enabled: false) }
  end

  test "two admins saving the same picture: the second save is refused" do
    image = make_boss_image
    stale = BossImage.find(image.id)
    image.update!(alt: "First")
    assert_raises(ActiveRecord::StaleObjectError) { stale.update!(alt: "Second") }
    assert_equal "First", image.reload.alt
  end

  test "a description with a control character or a text-direction override is invalid, and a NUL never reaches the database" do
    [ "nul\u0000byte", "bell\u0007", "flip\u202Eme", "iso\u2066x", "mark\u200Fx" ].each do |bad|
      image = build(alt: bad)
      assert_not image.valid?, bad.inspect
      assert_includes image.errors[:alt], "can't contain control characters or text-direction overrides"
      assert_not image.save
    end
    assert_predicate build(alt: "A castle with a moat\n\tand a bridge"), :valid?, "tabs and line breaks are squished, not refused"
    assert_predicate build(alt: "Un château \u{1F3F0} 城"), :valid?
  end

  test "the thumbnail version is the first 12 characters of the hash" do
    image = build.tap(&:save!)
    assert_equal image.sha256.first(12), image.version
  end

  test "with_library_lock yields the room left, never below zero, and counts what is there now" do
    with_stubbed_cap = lambda { |cap, &block| config = Bosses::ArtConfig.current.with(max_library_images: cap); stub_method(Bosses::ArtConfig, :current, -> { config }, &block) }
    make_boss_image
    make_boss_image
    with_stubbed_cap.call(5) { BossImage.with_library_lock { |room| assert_equal 3, room } }
    with_stubbed_cap.call(2) { BossImage.with_library_lock { |room| assert_equal 0, room } }
    with_stubbed_cap.call(1) { BossImage.with_library_lock { |room| assert_equal 0, room } }
  end
end
