# Serves a shop item's picture (the re-encoded WebP kept in shop_items; see ShopItem). Public on purpose: the landing page
# shows the shop's items to signed-out visitors. An item staff have archived is not on show any more, so its picture is
# served to staff only (everyone else gets the plain 404 an unknown path gets), and to a player whose goal it still is, since an archived goal stays
# theirs and the dashboard keeps showing it. The URLs the pages use carry `?v=<hash prefix>`,
# so a replaced picture is fetched fresh at once. `?cutout=1` serves the same picture with its backdrop removed, which the landing page shows on
# its stones. The headers, caches and cutout are ServesShopPictures'. The bytes come from the private R2 bucket when the item has an
# object key, else from Postgres, and only when the browser's cache is cold (a 304 needs neither); a cutout already made needs no read at all. If R2
# cannot answer it is a bare 503 with Retry-After, never a 404 and never another picture.
class ShopItemImagesController < ApplicationController
  include ServesShopPictures

  def show
    item = ShopItem.without_content.find_by(key: params[:key])
    raise ActionController::RoutingError, "Not Found" unless item&.image? && (item.active || may_see_archived?(item))

    send_shop_picture(ImageStore::Slots::SHOP, item)
  end

  private

  def may_see_archived?(item) = signed_in? && (current_user.admin? || current_user.prize_key == item.key)
end
