require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/admin_sign_in"

# Security, privacy and abuse regressions for the boss library and name list: each test pins a hole that was found in review and is now closed.
class BossImagesSecurityTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include AdminSignIn

  setup { Flipper.disable(:live_updates_paused) }

  def png(name, color) = upload_file(png_bytes(40, 20, color), name: name)

  # The cap is checked BEFORE the (slow, CPU-bound) re-encode and never again, so uploads that run at the same time each see the same free room
  # and together overfill the library. Simulated deterministically: while this request is re-encoding, another upload commits its pictures.
  test "two uploads running at once cannot together push the library past max_library_images" do
    as_admin
    config = Bosses::ArtConfig.current.with(max_library_images: 3)
    original = ShipImages::Processor.method(:call)
    interleaved = false
    racing = lambda do |upload, **kwargs|
      unless interleaved
        interleaved = true
        2.times { |index| make_boss_image(color: [ 200 + index, 1, 1 ]) } # the other request's pictures, committed meanwhile
      end
      original.call(upload, **kwargs)
    end

    stub_method(Bosses::ArtConfig, :current, -> { config }) do
      stub_method(ShipImages::Processor, :call, racing) do
        make_boss_image(color: [ 9, 9, 9 ]) # 1 of 3 used: room for 2, which is exactly what this request asks for
        post "/admin/bosses/images", params: { boss_image: { files: [ png("a.png", [ 10, 20, 30 ]), png("b.png", [ 30, 20, 10 ]) ] } }
      end
    end

    assert_operator BossImage.count, :<=, 3, "the library holds #{BossImage.count} pictures but its limit is 3"
  end

  # A NUL byte is a legal character in a form field but PostgreSQL refuses it in text: today it escapes as ArgumentError (a 500 page) from the
  # shared description of an upload and from a picture's own description. The name list already refuses control characters with a 422.
  test "a NUL byte in a picture description is a plain refusal, never an error page" do
    as_admin
    post "/admin/bosses/images", params: { boss_image: { files: [ png("a.png", [ 1, 2, 3 ]) ], alt: "bad\u0000alt" } }
    assert_includes [ 400, 422 ], response.status
    assert_equal 0, BossImage.count

    image = make_boss_image
    patch "/admin/bosses/images/#{image.id}", params: { boss_image: { alt: "bad\u0000alt", lock_version: image.lock_version } }
    assert_includes [ 400, 422 ], response.status
    assert_equal "A test boss", image.reload.alt
  end

  # `[[:cntrl:]]` does not cover format characters. A name that is only a zero-width space shows as a blank plate and an empty announcement for
  # a whole boss, and a right-to-left override reorders the sentence around it ("<name> has appeared at full health.") for every player.
  test "a name made only of invisible characters, or carrying a text-direction override, is refused" do
    as_admin
    get "/admin/bosses/names"
    version = css_select("#boss_names_version").first["value"]

    patch "/admin/bosses/names", params: { boss_names: { names: "​", version: version } }
    assert_response :unprocessable_content
    assert_equal 0, BossName.count, "an invisible name was saved"

    patch "/admin/bosses/names", params: { boss_names: { names: "Evil‮gnp.exe", version: version } }
    assert_response :unprocessable_content
    assert_equal 0, BossName.count, "a name with a right-to-left override was saved"
  end
end
