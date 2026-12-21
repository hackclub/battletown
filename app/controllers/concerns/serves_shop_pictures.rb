# For the two controllers that serve a shop picture: an item's (ShopItemImagesController) and a choice's (ShopOptionImagesController). Both are the
# re-encoded WebP the admin form stored, the same for everyone: cached by the browser for a day (private: no shared cache keeps it), revalidated by
# ETag (the SHA-256 of the bytes), never sniffed into another type and never allowed to run anything. `?cutout=1` serves it with its backdrop
# removed (ShopItems::Cutout).
#
# The bytes and the cutout are cached by the picture's hash, not by its row: a choice whose picture was copied from an item (the same bytes) reuses
# what the item's picture already made. Order inside an action, as ServesStoredImages says: who may see it first, then the conditional GET from
# the row's own hash (a 304 needs no read), then the bytes.
module ServesShopPictures
  extend ActiveSupport::Concern

  included do
    include ServesStoredImages
  end

  private

  # `record` was loaded without its bytes and may be shown to whoever asked.
  def send_shop_picture(slot, record)
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = "sandbox"
    expires_in 1.day, public: false
    cutout = params[:cutout].present?
    sha = slot.sha(record)
    return unless stale?(etag: [ sha, (cutout ? "cutout" : nil) ].compact.join("-"), public: false)

    send_data shop_picture_bytes(slot, record, cutout), type: ShopItem::CONTENT_TYPE, disposition: "inline"
  end

  # A shop picture is the same for everyone and the key names its hash, so it can never be stale: this process keeps the bytes it has sent
  # (ProcessCache), and the next browser with a cold cache costs no read from R2, Postgres or Solid Cache. The landing page asks for every item's
  # picture at once, and each read used to hold one of the few request threads.
  def shop_picture_bytes(slot, record, cutout)
    ProcessCache.fetch("shop_item_image/v1/#{slot.sha(record)}#{"/cutout" if cutout}") do
      cutout ? shop_cutout_bytes(slot, record) : stored_image_bytes(slot, record)
    end
  end

  # The derived image is cached by the picture's hash (it is not one of the stored images and holds nothing about a person), so a warm cache never
  # reads the picture again, from R2 or Postgres.
  def shop_cutout_bytes(slot, record)
    Rails.cache.fetch("shop_item_cutout/v1/#{slot.sha(record)}") { ShopItems::Cutout.call(stored_image_bytes(slot, record)) }
  end
end
