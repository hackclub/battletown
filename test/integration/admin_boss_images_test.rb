require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/admin_sign_in"

# The boss picture library (/admin/bosses/images): adding many pictures in one step, editing and deleting them, and the staff-only thumbnail.
class AdminBossImagesTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include AdminSignIn

  PATH = "/admin/bosses/images".freeze

  setup do
    Flipper.disable(:live_updates_paused)
  end

  def audit_rows(action) = AdminAuditEvent.where(action: action).order(:id).to_a

  def png(name, color = [ 200, 40, 40 ], width: 40, height: 20) = upload_file(png_bytes(width, height, color), name: name)

  def add(files, alt: nil)
    fields = { files: files }
    fields[:alt] = alt unless alt.nil?
    post PATH, params: { boss_image: fields }
  end

  # The config with some limits changed, for the block (built before the stub, which replaces `current`).
  def with_limits(**changes, &block)
    config = Bosses::ArtConfig.current.with(**changes)
    stub_method(Bosses::ArtConfig, :current, -> { config }, &block)
  end

  # --- who may use it ---

  test "signed-out visitors and non-admins get the plain 404 on every verb, and nothing is written" do
    image = make_boss_image
    requests = lambda do
      get PATH
      assert_response :not_found
      get "#{PATH}/#{image.id}"
      assert_response :not_found
      post PATH, params: { boss_image: { files: [ png("a.png") ] } }
      assert_response :not_found
      patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "Hacked", lock_version: image.lock_version } }
      assert_response :not_found
      put "#{PATH}/#{image.id}", params: { boss_image: { alt: "Hacked", lock_version: image.lock_version } }
      assert_response :not_found
      delete "#{PATH}/#{image.id}"
      assert_response :not_found
    end

    requests.call
    sign_in_as users(:onboarded)
    missing = (get("/definitely-not-a-page") && response.body)
    requests.call
    get PATH
    assert_equal missing, response.body

    assert_equal [ image.id ], BossImage.pluck(:id)
    assert_equal "A test boss", image.reload.alt
    assert_empty AdminAuditEvent.where("action LIKE 'boss_%'")
  end

  # --- the page ---

  test "the library page lists pictures as thumbnails with their state and never reads the picture bytes" do
    used = make_boss_image(alt: "A used one")
    off = make_boss_image(alt: "A switched-off one", enabled: false)
    make_boss(boss_image: used)
    as_admin
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/boss_images/i) }
    get PATH
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "title", text: "Admin boss pictures - Battletown"
    assert_select "ul.admin-boss-library li", 2
    assert_select "li#picture-#{used.id} img[src=?][alt=?]", "#{PATH}/#{used.id}?v=#{used.sha256.first(12)}", "A used one"
    assert_select "li#picture-#{used.id}", text: /On/
    assert_select "li#picture-#{used.id}", text: /Used by 1 boss/
    assert_select "li#picture-#{used.id} form[action=?][method=post]", "#{PATH}/#{used.id}" # the save form; no delete for a used picture
    assert_select "li#picture-#{used.id} input[value=delete]", 0
    assert_select "li#picture-#{off.id}", text: /Off/
    assert_select "li#picture-#{off.id}", text: /Not used yet/
    assert_select "li#picture-#{off.id} form[action=?] input[name=_method][value=delete]", "#{PATH}/#{off.id}"
    assert_select "h2", text: /The library \(2 pictures, 1 switched on\)/
    assert_empty statements.grep(/"boss_images"\."content"|boss_images\.\*|"content"/), "the list read picture bytes: #{statements.grep(/content/).first}"
  end

  test "the upload form takes several files at once and says what it accepts" do
    as_admin
    get PATH
    assert_select "form[action=?][enctype='multipart/form-data']", PATH
    assert_select "input[type=file][name='boss_image[files][]'][multiple][required]"
    assert_select "input[type=file][accept*='image/png']"
    assert_select "input[name='boss_image[alt]'][maxlength='200']"
    assert_select "#boss-files-hint", text: /up to 5 files an upload/
    assert_select "[data-controller='boss-image-picker'][data-boss-image-picker-max-value='5']"
  end

  test "an empty library warns that bosses use the built-in picture; one enabled picture clears the warning" do
    as_admin
    get PATH
    assert_select ".alert[data-variant=warning]", text: /No picture is switched on/
    assert_select "p.empty[data-variant=line]", text: /No pictures yet/
    make_boss_image
    get PATH
    assert_select ".alert[data-variant=warning]", 0
  end

  # --- adding many in one step ---

  test "several pictures are added in one step, enabled at once, with the generic description" do
    as_admin
    assert_difference -> { BossImage.count }, 3 do
      add([ png("a.png", [ 200, 40, 40 ]), png("b.png", [ 40, 200, 40 ]), png("c.png", [ 40, 40, 200 ]) ])
    end
    assert_redirected_to PATH
    assert_match(/Added 3 pictures\. They are in the pool/, flash[:notice])
    assert_nil flash[:alert]

    images = BossImage.order(:id).to_a
    assert(images.all?(&:enabled))
    assert_equal [ "A boss" ] * 3, images.map(&:alt)
    assert_equal images.map(&:id).sort, BossImage.eligible.pluck(:id).sort, "all three are in the pool for the next boss"
  end

  test "a description in the form applies to every picture of the upload" do
    as_admin
    add([ png("a.png", [ 1, 2, 3 ]), png("b.png", [ 4, 5, 6 ]) ], alt: "  A   grumpy   monster ")
    assert_equal [ "A grumpy monster" ] * 2, BossImage.order(:id).pluck(:alt)
    assert(BossImage.all.all?(&:enabled))
  end

  test "each saved picture writes one audit row with ids and sizes only" do
    as_admin
    add([ png("secret-name.png", [ 9, 9, 9 ]), png("other.png", [ 8, 8, 8 ]) ], alt: "Describes it")
    rows = audit_rows("boss_image_added")
    assert_equal 2, rows.size
    rows.zip(BossImage.order(:id)).each do |row, image|
      assert_equal [ "BossImage", image.id ], [ row.subject_type, row.subject_id ]
      assert_equal({ "boss_image_id" => image.id, "byte_size" => image.byte_size, "width" => image.width, "height" => image.height, "enabled" => true }, row.metadata)
      assert_equal users(:onboarded).id, row.actor_id
    end
    assert_no_match(/secret-name|other\.png|Describes it/, rows.map { |row| row.metadata.to_json }.join)
  end

  test "the stored picture is a re-encoded WebP: its hash and size are those of the stored bytes" do
    as_admin
    add([ png("a.png", [ 120, 30, 30 ], width: 64, height: 32) ])
    image = BossImage.find(BossImage.pick(:id))
    assert_equal "RIFF", image.content.byteslice(0, 4)
    assert_equal "WEBP", image.content.byteslice(8, 4)
    assert_equal Digest::SHA256.hexdigest(image.content), image.sha256
    assert_equal [ 64, 32, image.content.bytesize ], [ image.width, image.height, image.byte_size ]
  end

  test "location and camera details are removed, the orientation is applied and the long edge is scaled down" do
    as_admin
    add([ upload_file(jpeg_with_gps_exif(40, 20, orientation: 6), name: "phone.jpg", type: "image/jpeg") ])
    image = BossImage.find(BossImage.pick(:id))
    assert_equal [ 20, 40 ], [ image.width, image.height ], "turned upright"
    assert_empty webp_chunks(image.content) & [ "EXIF", "XMP ", "ICCP" ]

    with_limits(max_edge_px: 100) { add([ png("wide.png", [ 5, 6, 7 ], width: 300, height: 150) ]) }
    wide = BossImage.order(:id).last
    assert_equal [ 100, 50 ], [ wide.width, wide.height ]
  end

  test "a transparent PNG keeps its transparency" do
    as_admin
    colour = solid(30, 20, [ 200, 40, 40 ])
    half = Vips::Image.black(15, 20).new_from_image([ 255 ]).embed(0, 0, 30, 20, extend: :black)
    add([ upload_file(colour.bandjoin(half.cast(:uchar)).pngsave_buffer, name: "cutout.png") ])
    stored = Vips::Image.webpload_buffer(BossImage.find(BossImage.pick(:id)).content)
    assert_equal 4, stored.bands
    assert_equal 0, stored.extract_band(3).getpoint(25, 10).first, "the right half is still clear"
  end

  # --- refusals, file by file ---

  test "a good picture is still saved when another file in the same upload is refused, and the reason names the file" do
    as_admin
    assert_difference -> { BossImage.count }, 2 do
      add([ png("good-one.png", [ 1, 1, 1 ]), upload_file("just words, not a picture", name: "notes.png"), png("good-two.png", [ 2, 2, 2 ]) ])
    end
    assert_redirected_to PATH
    assert_match(/Added 2 pictures/, flash[:notice])
    assert_match(/Not added: Picture 2 \(notes\.png\): That doesn't look like a PNG, JPEG, WebP or GIF/, flash[:alert])
  end

  test "text, SVG, HTML and program files with an image extension are all refused and nothing is stored" do
    as_admin
    bad = {
      "words.png" => "plain words",
      "logo.png" => "<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'><script>alert(1)</script></svg>",
      "page.jpg" => "<html><body><script>alert(1)</script></body></html>",
      "run.png" => "MZ\x90\x00".b + ("\0".b * 64)
    }
    bad.each do |name, content|
      assert_no_difference -> { BossImage.count }, name do
        add([ upload_file(content, name: name) ])
      end
      assert_response :unprocessable_content, name
      assert_select ".error-summary li", text: /#{Regexp.escape(name)}\): That doesn't look like a PNG, JPEG, WebP or GIF/
    end
    assert_empty audit_rows("boss_image_added")
  end

  test "a picture with a script glued on after it is stored without the extra bytes" do
    as_admin
    add([ upload_file(png_bytes(30, 30, [ 3, 3, 3 ]) + "<script>alert('x')</script>".b, name: "poly.png") ])
    stored = BossImage.find(BossImage.pick(:id)).content
    assert_not_includes stored.b, "<script>"
    assert_not_includes stored.b, "alert"
  end

  test "a truncated picture is refused with a plain message" do
    as_admin
    bytes = png_bytes(200, 200, [ 10, 20, 30 ])
    assert_no_difference -> { BossImage.count } do
      add([ upload_file(bytes.byteslice(0, bytes.bytesize / 2), name: "cut.png") ])
    end
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /cut\.png\): We couldn't read that picture/
  end

  test "a file over the size limit and a picture over the megapixel limit are refused" do
    as_admin
    with_limits(max_upload_bytes: 2_000, max_megapixels: 1) do
      assert_no_difference -> { BossImage.count } do
        add([ upload_file(png_bytes(40, 40) + ("\0".b * 3_000), name: "heavy.png") ])
        assert_select ".error-summary li", text: /heavy\.png\): That file is 0\.0 MB; the limit is 0\.002 MB for each picture/
      end
    end
    with_limits(max_megapixels: 1) do
      assert_no_difference -> { BossImage.count } do
        add([ upload_file(png_bytes(1100, 1000), name: "huge.png") ])
        assert_response :unprocessable_content
        assert_select ".error-summary li", text: /huge\.png\): That picture is too large \(1 megapixels\)\. The limit is 1 megapixels/
      end
    end
  end

  test "the same picture twice is skipped as already in the library, in one upload and across uploads" do
    as_admin
    add([ png("one.png", [ 50, 60, 70 ]), png("again.png", [ 50, 60, 70 ]), png("two.png", [ 70, 60, 50 ]) ])
    assert_equal 2, BossImage.count
    assert_match(/Added 2 pictures/, flash[:notice])
    assert_match(/Picture 2 \(again\.png\): Already in the library\./, flash[:alert])

    assert_no_difference -> { BossImage.count } do
      add([ png("third-try.png", [ 50, 60, 70 ]) ])
    end
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /Picture 1 \(third-try\.png\): Already in the library\./
    assert_equal 2, audit_rows("boss_image_added").size
  end

  test "a description over 200 characters refuses the whole upload and saves nothing" do
    as_admin
    assert_no_difference -> { BossImage.count } do
      add([ png("a.png") ], alt: "a" * 201)
    end
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /The description can be up to 200 characters/
    assert_empty audit_rows("boss_image_added")
    add([ png("a.png") ], alt: "a" * 200)
    assert_equal "a" * 200, BossImage.pick(:alt)
  end

  test "more files than one upload takes, no files at all, and a full library are each a 422 with nothing saved" do
    as_admin
    files = Array.new(6) { |index| png("p#{index}.png", [ index, 10, 10 ]) }
    assert_no_difference -> { BossImage.count } do
      add(files)
      assert_response :unprocessable_content
      assert_select ".error-summary li", text: /up to 5 pictures at a time\. You chose 6/

      post PATH, params: { boss_image: { alt: "nothing here" } }
      assert_response :unprocessable_content
      assert_select ".error-summary li", text: /Choose at least one picture/

      post PATH, params: { boss_image: { files: [ "not a file" ] } }
      assert_response :unprocessable_content
      assert_select ".error-summary li", text: /That wasn't a file we could read/
    end

    with_limits(max_library_images: 2) do
      make_boss_image
      make_boss_image
      assert_no_difference -> { BossImage.count } do
        add([ png("late.png", [ 99, 1, 1 ]) ])
        assert_response :unprocessable_content
        assert_select ".error-summary li", text: /holds at most 2 pictures and has room for 0 more/
      end
    end
    assert_empty audit_rows("boss_image_added")
  end

  test "a hand-made request with a string or a hash where the form or the file list belongs is a plain 422, never an error page" do
    as_admin
    assert_no_difference -> { BossImage.count } do
      post PATH, params: { boss_image: "oops" }
      assert_response :unprocessable_content
      assert_select ".error-summary li", text: /Choose at least one picture/

      post PATH, params: { boss_image: { files: { "0" => "x" }, alt: [ "x" ] } }
      assert_response :unprocessable_content
      assert_select ".error-summary li", text: /Choose at least one picture/
    end
  end

  test "an upload that would overfill the library is refused whole, not saved in part" do
    as_admin
    with_limits(max_library_images: 3) do
      make_boss_image
      make_boss_image
      assert_no_difference -> { BossImage.count } do
        add([ png("a.png", [ 11, 1, 1 ]), png("b.png", [ 12, 1, 1 ]) ])
      end
      assert_response :unprocessable_content
      assert_select ".error-summary li", text: /room for 1 more/
    end
  end

  test "a library filled by another upload while this one was being processed refuses this one whole, under the lock" do
    as_admin
    with_limits(max_library_images: 3) do
      make_boss_image
      real = ShipImages::Processor.method(:call)
      first = true
      stub_method(ShipImages::Processor, :call, lambda { |*args, **kwargs|
        if first
          first = false
          make_boss_image while BossImage.count < 3 # what a second admin's upload does after this one's room check
        end
        real.call(*args, **kwargs)
      }) do
        add([ png("a.png", [ 11, 1, 1 ]), png("b.png", [ 12, 1, 1 ]) ])
      end
      assert_response :unprocessable_content
      assert_select ".error-summary li", text: /holds at most 3 pictures and has room for 0 more/
      assert_equal 3, BossImage.count, "only the other upload's pictures are there"
      assert_empty audit_rows("boss_image_added")
    end
  end

  test "a refused upload redraws the library page with the pictures that are already there" do
    make_boss_image(alt: "Keep me")
    as_admin
    add([ upload_file("x", name: "bad.png") ])
    assert_response :unprocessable_content
    assert_select "li img[alt='Keep me']", 1
  end

  # --- editing ---

  test "staff can describe a picture and switch it off and on again, one audit row per change" do
    image = make_boss_image(alt: "Old words")
    as_admin
    patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "  New   words ", enabled: "0", lock_version: image.lock_version } }
    assert_redirected_to "#{PATH}#picture-#{image.id}"
    assert_equal "Saved the picture.", flash[:notice]
    image.reload
    assert_equal [ "New words", false ], [ image.alt, image.enabled ]
    assert_empty BossImage.eligible

    row = audit_rows("boss_image_updated").sole
    assert_equal({ "boss_image_id" => image.id, "enabled" => false, "changed" => "alt enabled" }, row.metadata)
    assert_no_match(/words/i, row.metadata.to_json)

    put "#{PATH}/#{image.id}", params: { boss_image: { alt: "New words", enabled: "1", lock_version: image.reload.lock_version } }
    assert_redirected_to "#{PATH}#picture-#{image.id}"
    assert_predicate image.reload, :enabled
    assert_equal({ "boss_image_id" => image.id, "enabled" => true, "changed" => "enabled" }, audit_rows("boss_image_updated").last.metadata)
  end

  test "saving a picture without changing anything writes nothing" do
    image = make_boss_image(alt: "Same")
    as_admin
    patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "Same", enabled: "1", lock_version: image.lock_version } }
    assert_redirected_to "#{PATH}#picture-#{image.id}"
    assert_equal "Nothing to change.", flash[:notice]
    assert_empty audit_rows("boss_image_updated")
  end

  test "an emptied description goes back to the generic one, so a picture in the pool always has alt text, and the flash says so" do
    image = make_boss_image(alt: "Old words")
    as_admin
    patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "   ", enabled: "1", lock_version: image.lock_version } }
    assert_redirected_to "#{PATH}#picture-#{image.id}"
    assert_equal "A boss", image.reload.alt
    assert_predicate image, :enabled
    assert_equal "The description was reset to the default, A boss.", flash[:notice]
    assert_equal "alt", audit_rows("boss_image_updated").last.metadata["changed"]
  end

  test "blanking a description that was already the default says it stays the default, not 'Nothing to change'" do
    image = make_boss_image(alt: "A boss")
    as_admin
    patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "", enabled: "1", lock_version: image.lock_version } }
    assert_equal "The description was empty, so it stays the default, A boss. Nothing else changed.", flash[:notice]
    assert_empty audit_rows("boss_image_updated")
  end

  test "blanking the description while switching the picture off saves both and says both" do
    image = make_boss_image(alt: "Old words")
    as_admin
    patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "", enabled: "0", lock_version: image.lock_version } }
    assert_equal "Saved the picture. The description was reset to the default, A boss.", flash[:notice]
    assert_equal [ "A boss", false ], [ image.reload.alt, image.enabled ]
  end

  test "blanking a description that was already the default while switching the picture off does not claim it was reset" do
    image = make_boss_image(alt: "A boss")
    as_admin
    patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "", enabled: "0", lock_version: image.lock_version } }
    assert_equal "Saved the picture. The description was empty, so it stays the default, A boss.", flash[:notice]
    assert_equal [ "A boss", false ], [ image.reload.alt, image.enabled ]
  end

  test "a form that does not send the description keeps the old flashes" do
    image = make_boss_image(alt: "Same")
    as_admin
    patch "#{PATH}/#{image.id}", params: { boss_image: { enabled: "0", lock_version: image.lock_version } }
    assert_equal "Saved the picture.", flash[:notice]
    patch "#{PATH}/#{image.id}", params: { boss_image: { enabled: "0", lock_version: image.reload.lock_version } }
    assert_equal "Nothing to change.", flash[:notice]
  end

  test "a NUL byte or another control character in a description is a friendly 422 on both forms, never an error page" do
    image = make_boss_image(alt: "Keep")
    as_admin
    [ "bad\u0000byte", "bell\u0007", "esc\u001Bx", "flip\u202Eme", "iso\u2067late" ].each do |alt|
      patch "#{PATH}/#{image.id}", params: { boss_image: { alt: alt, enabled: "1", lock_version: image.lock_version } }
      assert_response :unprocessable_content, alt.inspect
      assert_select ".error-summary li", text: /Description can't contain control characters or text-direction overrides/
      assert_equal "Keep", image.reload.alt

      assert_no_difference -> { BossImage.count } do
        add([ png("new.png", [ 9, 9, 9 ]) ], alt: alt)
      end
      assert_response :unprocessable_content, alt.inspect
      assert_select ".error-summary li", text: /The description can't contain control characters or text-direction overrides/
    end
    assert_empty audit_rows("boss_image_updated")
    assert_empty audit_rows("boss_image_added")
  end

  test "a description over 200 characters is a 422 and the picture is unchanged" do
    image = make_boss_image(alt: "Short")
    as_admin
    patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "a" * 201, enabled: "1", lock_version: image.lock_version } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /Description is too long/
    assert_equal "Short", image.reload.alt
    assert_empty audit_rows("boss_image_updated")
  end

  test "two admins editing the same picture: the second save is refused with a friendly message and the first change stays" do
    image = make_boss_image(alt: "Start")
    stale = image.lock_version
    as_admin
    patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "First", enabled: "1", lock_version: stale } }
    assert_redirected_to "#{PATH}#picture-#{image.id}"

    patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "Second", enabled: "1", lock_version: stale } }
    assert_redirected_to "#{PATH}#picture-#{image.id}"
    assert_match(/Someone else changed that picture/, flash[:alert])

    [ "", "99999999999999999999" ].each do |version|
      patch "#{PATH}/#{image.id}", params: { boss_image: { alt: "Third", enabled: "1", lock_version: version } }
      assert_match(/Someone else changed that picture/, flash[:alert])
    end
    assert_equal "First", image.reload.alt
    assert_equal 1, audit_rows("boss_image_updated").size
  end

  test "editing an unknown picture is a 404" do
    as_admin
    patch "#{PATH}/0", params: { boss_image: { alt: "x", lock_version: 0 } }
    assert_response :not_found
    patch "#{PATH}/abc", params: { boss_image: { alt: "x", lock_version: 0 } }
    assert_response :not_found
  end

  # --- deleting ---

  test "a picture no boss used is deleted and the deletion is audited" do
    image = make_boss_image
    as_admin
    assert_difference -> { BossImage.count }, -1 do
      delete "#{PATH}/#{image.id}"
    end
    assert_redirected_to PATH
    assert_equal "Deleted the picture.", flash[:notice]
    row = audit_rows("boss_image_removed").sole
    assert_equal [ "BossImage", image.id ], [ row.subject_type, row.subject_id ]
    assert_equal({ "boss_image_id" => image.id, "byte_size" => image.byte_size, "width" => image.width, "height" => image.height }, row.metadata)
  end

  test "a picture a boss used cannot be deleted: the row stays, and nothing is audited" do
    image = make_boss_image
    boss = make_boss(boss_image: image)
    as_admin
    assert_no_difference -> { BossImage.count } do
      delete "#{PATH}/#{image.id}"
    end
    assert_redirected_to PATH
    assert_match(/used by 1 boss, so it can't be deleted\. Switch it off instead/, flash[:alert])
    assert_equal image.id, boss.reload.boss_image_id
    assert_empty audit_rows("boss_image_removed")
  end

  test "if a boss takes the picture between the check and the delete, the database refuses and staff get the same message" do
    image = make_boss_image
    boss = make_boss
    as_admin
    original = BossImage.instance_method(:destroy!)
    BossImage.define_method(:destroy!) { |*args| Boss.where(id: boss.id).update_all(boss_image_id: id); original.bind_call(self, *args) }
    begin
      delete "#{PATH}/#{image.id}"
    ensure
      BossImage.define_method(:destroy!, original)
    end
    assert_redirected_to PATH
    assert_match(/can't be deleted/, flash[:alert])
    assert BossImage.exists?(image.id)
    assert_empty audit_rows("boss_image_removed")
  end

  # --- the staff thumbnail ---

  test "the thumbnail is a WebP for staff, cached privately for a day and revalidated by ETag" do
    image = make_boss_image
    as_admin
    get "#{PATH}/#{image.id}"
    assert_response :success
    assert_equal "image/webp", response.media_type
    assert_equal BossImage.content_for(image.id), response.body.b
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_equal "sandbox", response.headers["Content-Security-Policy"]
    cache = response.headers["Cache-Control"].to_s
    assert_includes cache, "max-age=86400"
    assert_includes cache, "private"
    assert_not_includes cache, "no-store"
    assert_not_includes cache, "public"

    etag = response.headers["ETag"]
    assert_predicate etag, :present?
    get "#{PATH}/#{image.id}", headers: { "If-None-Match" => etag }
    assert_response :not_modified
    assert_empty response.body
  end

  test "the library's thumbnail URL carries the picture's version, like the public boss art route, and still serves" do
    image = make_boss_image
    other = make_boss_image
    as_admin
    get PATH
    assert_select "li#picture-#{image.id} img[src=?]", "#{PATH}/#{image.id}?v=#{image.sha256.first(12)}"
    assert_select "li#picture-#{other.id} img[src=?]", "#{PATH}/#{other.id}?v=#{other.sha256.first(12)}"
    assert_not_equal image.version, other.version, "another picture, another URL"

    get "#{PATH}/#{image.id}?v=#{image.version}"
    assert_response :success
    assert_equal BossImage.content_for(image.id), response.body.b
  end

  test "the thumbnail's bytes are read once, and an unknown id is a 404" do
    image = make_boss_image
    as_admin
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/"boss_images"\."content"/i) && payload[:sql].start_with?("SELECT") }
    get "#{PATH}/#{image.id}"
    ActiveSupport::Notifications.unsubscribe(subscriber)
    assert_equal 1, statements.size, statements.inspect
    get "#{PATH}/#{image.id + 1000}"
    assert_response :not_found
  end

  # --- logs ---

  test "the files, description and bytes of the library forms are filtered from the log, and no file name reaches it" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    filtered = filter.filter("boss_image" => { "files" => [ "castle.png" ], "alt" => "A castle", "content" => "bytes", "lock_version" => "3" }, "boss_names" => { "names" => "Gary", "add" => "Kevin" })
    assert_equal "[FILTERED]", filtered.dig("boss_image", "files")
    assert_equal "[FILTERED]", filtered.dig("boss_image", "alt")
    assert_equal "[FILTERED]", filtered.dig("boss_image", "content")
    assert_equal "3", filtered.dig("boss_image", "lock_version"), "the version is not secret"
    assert_equal "[FILTERED]", filtered.dig("boss_names", "names")
    assert_equal "[FILTERED]", filtered.dig("boss_names", "add")
    old = filter.filter("boss" => { "art_alt" => "words", "art_upload" => "file", "art_content" => "bytes" })["boss"] # the old weekly-boss names stay filtered
    assert_equal [ "[FILTERED]" ] * 3, old.values
    plain = filter.filter("boss_setting" => { "next_hp" => "500", "next_hp_per_hour" => "10" })["boss_setting"]
    assert_equal({ "next_hp" => "500", "next_hp_per_hour" => "10" }, plain, "numbers are not secret and stay readable")

    as_admin
    io = StringIO.new
    original = [ Rails.logger, ActionController::Base.logger ]
    Rails.logger = ActionController::Base.logger = ActiveSupport::Logger.new(io) # the "Parameters:" line is the controller's, not the router's
    begin
      add([ png("my-real-name-photo.png", [ 70, 80, 90 ]) ], alt: "Visible description")
    ensure
      Rails.logger, ActionController::Base.logger = original
    end
    assert_includes io.string, "Processing by Admin::BossImagesController#create"
    assert_includes io.string, "Parameters:"
    assert_includes io.string, '"files" => "[FILTERED]"'
    assert_not_includes io.string, "my-real-name-photo"
    assert_not_includes io.string, "Visible description"
  end
end
