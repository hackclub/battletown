require "vips"

module ShopItems
  # The landing page's version of a prize picture: the product alone, with its backdrop removed and the empty margins
  # trimmed, so every prize sits on its stone at the same size whatever the shot looked like.
  #
  # The stored picture (ShopItem#image_content) is never changed. This is made from it on request (ShopItemImagesController
  # `?cutout=1`) and cached by the picture's hash, so an existing prize needs no migration and a replaced picture gets a fresh one.
  #
  #  1. Look at the picture on white (a picture that already has transparency is laid on white first).
  #  2. Mark the near-white pixels (every channel within TOLERANCE of white), and keep only the marked areas that touch the
  #     picture's edge: a flood fill from the edges. White inside the product (a white mouse, a label, a screen) is not
  #     connected to the edge through white, so it stays.
  #  3. Shrink what is kept by a pixel and soften its edge, so no pale halo is left around the product.
  #  4. Trim the transparent margins.
  #
  # Anything unexpected (a picture that is all background, one libvips cannot read) gives back the original bytes unchanged.
  module Cutout
    module_function

    WORK_EDGE = 800     # pictures are worked on at this size at most (never scaled up)
    TOLERANCE = 14      # a pixel is background when every channel is at least 255 - TOLERANCE
    MAX_LABELS = 60_000 # maplut indexes with 16 bits
    ALPHA_FLOOR = 10    # alpha at or below this counts as empty when trimming
    PAD = 2
    QUALITY = 88

    ERODE = Vips::Image.new_from_array([ [ 255, 255, 255 ], [ 255, 255, 255 ], [ 255, 255, 255 ] ]).freeze

    def call(bytes)
      image = Vips::Image.webpload_buffer(bytes)
      image = image.thumbnail_image(WORK_EDGE, height: WORK_EDGE, size: :down)
      rgb, original_alpha = split(image)
      flat = flatten_on_white(rgb, original_alpha)
      alpha = foreground_alpha(flat)
      alpha = (alpha * (original_alpha / 255.0)).cast(:uchar) if original_alpha
      crop(rgb.bandjoin(alpha)) || bytes
    rescue Vips::Error, StandardError => error
      Rails.logger.warn("ShopItems::Cutout: left a picture as it was (#{error.class}: #{error.message.to_s.first(120)})")
      bytes
    end

    def split(image)
      image = image.colourspace(:srgb) unless image.interpretation == :srgb
      image = image.cast(:uchar)
      image.bands >= 4 ? [ image.extract_band(0, n: 3), image.extract_band(3) ] : [ image.extract_band(0, n: 3), nil ]
    end

    def flatten_on_white(rgb, alpha)
      return rgb unless alpha

      rgb.bandjoin(alpha).flatten(background: [ 255, 255, 255 ])
    end

    # 255 where the product is, 0 where the backdrop is.
    def foreground_alpha(flat)
      near_white = (flat > (255 - TOLERANCE - 1)).bandbool(:and) # 255 or 0
      background = edge_connected(near_white)
      product = background.invert
      product.morph(ERODE, :erode).gaussblur(0.9).cast(:uchar)
    end

    # Of the near-white pixels, only those joined to the picture's edge through other near-white pixels.
    def edge_connected(near_white)
      labels = near_white.labelregions.cast(:uint)
      candidates = (near_white > 0).ifthenelse(labels.add(1), 0).cast(:uint)
      count = candidates.max.to_i + 1
      raise "too many regions (#{count})" if count > MAX_LABELS

      touching = edge_labels(candidates)
      lut = Array.new(count) { |label| touching.include?(label) ? 255 : 0 }
      candidates.maplut(Vips::Image.new_from_array([ lut ])).cast(:uchar)
    end

    # The labels present on the four sides, except 0 (not near-white).
    def edge_labels(candidates)
      width = candidates.width
      height = candidates.height
      strips = [ candidates.crop(0, 0, width, 1), candidates.crop(0, height - 1, width, 1),
                 candidates.crop(0, 0, 1, height), candidates.crop(width - 1, 0, 1, height) ]
      strips.flat_map { |strip| strip.write_to_memory.unpack("L*") }.uniq - [ 0 ]
    end

    def crop(rgba)
      alpha = rgba.extract_band(3)
      return if alpha.max <= ALPHA_FLOOR

      left, top, width, height = alpha.find_trim(threshold: ALPHA_FLOOR, background: [ 0 ])
      return if width.zero? || height.zero?

      left = [ left - PAD, 0 ].max
      top = [ top - PAD, 0 ].max
      width = [ width + 2 * PAD, rgba.width - left ].min
      height = [ height + 2 * PAD, rgba.height - top ].min
      rgba.crop(left, top, width, height).webpsave_buffer(Q: QUALITY, strip: true)
    end
  end
end
