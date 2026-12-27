require "test_helper"

class ShopItemsCutoutTest < ActiveSupport::TestCase
  # A white mouse shot on a white backdrop: a pale grey outline around a pure-white body, with a darker button line inside.
  # The body is white like the backdrop, but only the outline separates the two, so it must survive.
  def white_mouse_webp
    canvas = (Vips::Image.black(400, 500, bands: 3) + 255).cast(:uchar).copy(interpretation: :srgb)
    canvas = canvas.draw_circle([ 196, 196, 196 ], 200, 260, 150, fill: true)
    canvas = canvas.draw_circle([ 255, 255, 255 ], 200, 260, 144, fill: true)
    canvas = canvas.draw_line([ 150, 150, 150 ], 200, 130, 200, 250)
    canvas.webpsave_buffer(Q: 95)
  end

  def alpha_at(image, x, y) = image.extract_band(3).getpoint(x, y).first

  test "the result has an alpha channel and is trimmed to the product" do
    out = ShopItems::Cutout.call(white_mouse_webp)
    image = Vips::Image.webpload_buffer(out)
    assert_equal 4, image.bands
    assert_operator image.width, :<, 400
    assert_operator image.height, :<, 500
    assert_operator image.height, :>, 300
  end

  test "the backdrop is removed from the corners" do
    image = Vips::Image.webpload_buffer(ShopItems::Cutout.call(white_mouse_webp))
    assert_equal 0, alpha_at(image, 0, 0)
    assert_equal 0, alpha_at(image, image.width - 1, image.height - 1)
  end

  test "the white mouse keeps its body" do
    image = Vips::Image.webpload_buffer(ShopItems::Cutout.call(white_mouse_webp))
    centre = [ image.width / 2 - 25, image.height / 2 ]
    assert_equal 255, alpha_at(image, *centre), "the white body must stay opaque"
    assert_equal 255, alpha_at(image, image.width / 2 - 60, image.height / 2 + 40)
  end

  test "a picture that is only backdrop comes back unchanged" do
    blank = (Vips::Image.black(40, 40, bands: 3) + 255).cast(:uchar).copy(interpretation: :srgb).webpsave_buffer
    assert_equal blank, ShopItems::Cutout.call(blank)
  end

  test "bytes that are not a picture come back unchanged" do
    assert_equal "nope", ShopItems::Cutout.call("nope")
  end
end
