# Serves a shop choice's own picture ("White" shows the white mouse; see ShopOption), with the same headers, caches and `?cutout=1` as an item's
# (ServesShopPictures). Public like an item's picture, but only while players can see the choice: the `shop_options` flag is on and the item, the
# group and the choice are all active. Otherwise it is served to staff only, and everyone else gets the plain 404 an unknown path gets, so an
# unreleased or archived choice's picture never leaks. The URLs the pages use carry `?v=<hash prefix>`, so a replaced picture is fetched fresh.
class ShopOptionImagesController < ApplicationController
  include ServesShopPictures

  def show
    item = ShopItem.without_content.find_by(key: params[:key])
    group = item && ShopOptionGroup.find_by(shop_item_id: item.id, key: params[:group_key])
    option = group && ShopOption.without_content.find_by(shop_option_group_id: group.id, key: params[:option_key])
    raise ActionController::RoutingError, "Not Found" unless option&.image? && (on_show?(item, group, option) || (signed_in? && current_user.admin?))

    send_shop_picture(ImageStore::Slots::OPTION, option)
  end

  private

  # What a player could see in the shop: the choice is offered (the same rule as ShopItems::Catalogue and Prize#option_groups).
  def on_show?(item, group, option) = Features.enabled?(:shop_options) && item.active && group.active && option.active
end
