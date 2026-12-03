# Serves a shop item's picture (the re-encoded WebP kept in shop_items; see ShopItem). Public on purpose: the landing page
# shows the shop's items to signed-out visitors. An item staff have archived is not on show any more, so its picture is
# served to staff only (everyone else gets the plain 404 an unknown path gets). The picture is the same for everyone, so
# it is cached by the browser for a day (private: no shared cache keeps it), revalidated by ETag (the SHA-256 of the
# bytes), never sniffed into another type and never allowed to run anything. The URLs the pages use carry `?v=<hash prefix>`,
# so a replaced picture is fetched fresh at once. `?cutout=1` serves the same picture with its backdrop removed (ShopItems::Cutout,
# kept in the cache by the picture's hash), which the landing page shows on its stones. The bytes come from the private R2 bucket when the item has an
# object key, else from Postgres, and only when the browser's cache is cold (a 304 needs neither); a cutout already made needs no read at all. If R2
# cannot answer it is a bare 503 with Retry-After, never a 404 and never another picture.
class ShopItemImagesController < ApplicationController
  include ServesStoredImages

  def show
    item = ShopItem.without_content.find_by(key: params[:key])
    raise ActionController::RoutingError, "Not Found" unless item&.image? && (item.active || (signed_in? && current_user.admin?))

    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = "sandbox"
    expires_in 1.day, public: false
    cutout = params[:cutout].present?
    return unless stale?(etag: [ item.image_sha256, (cutout ? "cutout" : nil) ].compact.join("-"), public: false)

    send_data image_bytes(item, cutout), type: ShopItem::CONTENT_TYPE, disposition: "inline"
  end

  private

  # A shop picture is the same for everyone and the key names its hash, so it can never be stale: this process keeps the bytes it has sent
  # (ProcessCache), and the next browser with a cold cache costs no read from R2, Postgres or Solid Cache. The landing page asks for every item's
  # picture at once, and each read used to hold one of the few request threads.
  def image_bytes(item, cutout)
    ProcessCache.fetch("shop_item_image/v1/#{item.image_sha256}#{"/cutout" if cutout}") do
      cutout ? cutout_bytes(item) : stored_image_bytes(ImageStore::Slots::SHOP, item)
    end
  end

  # The derived image is cached by the picture's hash (it is not one of the stored images and holds nothing about a person), so a warm cache never
  # reads the picture again, from R2 or Postgres.
  def cutout_bytes(item)
    Rails.cache.fetch("shop_item_cutout/v1/#{item.image_sha256}") { ShopItems::Cutout.call(stored_image_bytes(ImageStore::Slots::SHOP, item)) }
  end
end
