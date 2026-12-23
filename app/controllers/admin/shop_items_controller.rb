module Admin
  # The shop catalogue for staff (/admin/shop): list (active and archived tabs, in shop order), add, edit, archive and restore,
  # move up and down. Items are found by key, the key and kind are set once, and nothing is ever deleted: archiving hides an
  # item from the shop, landing page and prize picker while orders and picks that name it stay valid. Prices are coins only. A sale is the
  # optional `was_coins` (the old price, shown struck through); the price people pay is still `coins`.
  #
  # Pictures go through the same safe re-encode as ship screenshots (ShipImages::Processor with ShopItems::Config). Two admins
  # saving the same item at once are caught by `lock_version` (the second sees "someone else changed this"). The page shows
  # aggregates only (orders by status, how many people picked an item): no names. Every change is recorded in the staff audit trail (AdminAudit), in the same transaction as the change.
  #
  # With the flag `r2_storage` on, a new picture is PUT to the private R2 bucket in `apply_picture`, before the save transaction (a network call
  # never goes inside it); a failed put is a message and nothing is saved. An object the save did not use (a validation error, a stale
  # lock_version) is queued for deletion afterwards, and the replaced or removed picture's old object is queued by the save itself (ImageStore::Backed).
  class ShopItemsController < BaseController
    # The picture's columns, which the audit trail reports as the one word "picture" (never a key).
    PICTURE_COLUMNS = %w[image_content image_width image_height image_byte_size image_sha256 image_storage_key image_storage_content_type].freeze

    before_action :set_item, only: %i[edit update archive restore move]

    def index
      @view = params[:view] == "archived" ? "archived" : "active"
      everything = ShopItem.without_content.in_order.to_a
      @counts = { "active" => everything.count(&:active), "archived" => everything.count { |item| !item.active } }
      @items = everything.select { |item| item.active == (@view == "active") }
      @empty = everything.empty?
      @orders = Order.group(:prize_key, :status).count
      @picks = User.where.not(prize_key: nil).group(:prize_key).count
      @option_groups = ShopOptionGroup.group(:shop_item_id).count # for the "Options" badge; counts only
      @costs = ShopItemCost.where(shop_item_id: @items.map(&:id)).group_by(&:shop_item_id) # the blended cost and what an hour is worth
      @spend = ShopItems::Spend.call # what orders cost per approved hour (aggregates only)
    end

    def new
      @item = ShopItem.new(coins: 10, tier: "shop", kind: "regular", active: true, position: next_position)
    end

    def create
      @item = ShopItem.new(create_params)
      @item.position = next_position if @item.position.nil?
      problem = apply_picture
      if problem.nil? && save_item { audit("shop_item_created", coins: @item.coins, kind: @item.kind, active: @item.active, picture: @item.image?, **created_sale) }
        redirect_to admin_shop_items_path, notice: "Added #{@item.name}.", status: :see_other
      else
        report(problem)
        render :new, status: :unprocessable_content
      end
    ensure
      finish_staged_picture
    end

    def edit
      load_stats
    end

    def update
      @item.assign_attributes(update_params)
      problem = apply_picture
      changed = []
      if problem.nil? && save_item { changed = audit_update }
        redirect_to admin_shop_items_path(view: view_of(@item)), notice: (changed.any? ? "Saved #{@item.name}." : "Nothing to change on #{@item.name}."), status: :see_other
      else
        report(problem)
        load_stats
        render :edit, status: :unprocessable_content
      end
    rescue ActiveRecord::StaleObjectError, ActiveModel::RangeError # an absurd lock_version cannot match the row either
      redirect_to admin_edit_shop_item_path(@item.key), alert: "Someone else changed #{@item.name_was} while you were editing. The form now shows their version: make your change again.", status: :see_other
    ensure
      finish_staged_picture
    end

    def archive
      set_active(false, "shop_item_archived", "Archived #{@item.name}. It is hidden from the shop, the landing page and the prize picker; orders and picks that name it still work.")
    end

    def restore
      set_active(true, "shop_item_restored", "Restored #{@item.name}. It is back in the shop, on the landing page and in the prize picker.")
    end

    def move
      direction = params[:direction].to_s
      return redirect_to(admin_shop_items_path(view: view_of(@item)), alert: "That wasn't a direction.", status: :see_other) unless ShopItems::Reorder::DIRECTIONS.include?(direction)

      moved = ShopItem.transaction do
        ShopItems::Reorder.call(key: @item.key, direction: direction).tap { |did_move| audit("shop_item_reordered", direction: direction) if did_move }
      end
      redirect_to admin_shop_items_path(view: view_of(@item), anchor: "item-#{@item.key}"), status: :see_other,
                  notice: (moved ? "Moved #{@item.name} #{direction}." : "#{@item.name} is already at the #{direction == 'up' ? 'top' : 'bottom'}.")
    end

    private

    def set_item = @item = ShopItem.find_by!(key: params[:key])

    def view_of(item) = item.active ? "active" : "archived"

    def next_position = ShopItem.maximum(:position).to_i + 1

    def item_params = params.expect(shop_item: %i[name description emoji coins was_coins tier position lock_version requires_shipping])

    # The key and the kind are chosen once, here, and never again. A free signup item is only offered while none exists.
    def create_params
      permitted = params.expect(shop_item: %i[key kind name description emoji coins was_coins tier position active requires_shipping])
      attributes = permitted.to_h.symbolize_keys
      attributes[:key] = attributes[:key].to_s.strip
      attributes[:kind] = "regular" unless ShopItem::KINDS.include?(attributes[:kind])
      attributes[:active] = ActiveModel::Type::Boolean.new.cast(attributes[:active])
      attributes[:requires_shipping] = ActiveModel::Type::Boolean.new.cast(attributes.fetch(:requires_shipping, true))
      free = %w[free_signup event].include?(attributes[:kind])
      attributes.except(:coins, :was_coins).merge(coins: free ? 0 : attributes[:coins], was_coins: free ? nil : attributes[:was_coins])
    end

    def update_params
      attributes = item_params.to_h.symbolize_keys
      attributes.merge!(coins: 0, was_coins: nil) if @item.coinless?
      attributes[:requires_shipping] = ActiveModel::Type::Boolean.new.cast(attributes[:requires_shipping]) if attributes.key?(:requires_shipping)
      attributes
    end

    # The picture field: a new upload replaces the picture, "Remove the picture" clears it. Returns the reason in words when the
    # upload cannot be used (nothing is saved then), nil otherwise.
    def apply_picture
      fields = params[:shop_item]
      return unless fields.respond_to?(:key?)

      upload = fields[:image]
      if upload.present?
        return "That wasn't a file we could read." unless upload.respond_to?(:tempfile)

        @item.attach_image(ShipImages::Processor.call(upload, config: ShopItems::Config.current), actor: current_user)
      elsif fields[:remove_image] == "1"
        @item.remove_image
      end
      nil
    rescue ShipImages::Rejected => error
      error.message
    rescue ImageStore::Error => error
      ImageStore::Friendly.message(error, actor: current_user)
    end

    # An object put to R2 for this save that no row uses (the save failed): queued for deletion. A no-op when the save went through.
    def finish_staged_picture
      ImageStore::Staging.finish!(@item&.r2_staged_keys)
    end

    def report(problem)
      @item.valid?
      @item.errors.add(:base, "The picture: #{problem}") if problem
    end

    def set_active(value, action, message)
      if @item.active == value
        redirect_to admin_shop_items_path(view: view_of(@item)), notice: "#{@item.name} was already #{value ? 'in the shop' : 'archived'}.", status: :see_other
        return
      end

      ShopItem.transaction do
        @item.update!(active: value)
        audit(action)
      end
      redirect_to admin_shop_items_path(view: view_of(@item)), notice: message, status: :see_other
    rescue ActiveRecord::StaleObjectError
      redirect_to admin_shop_items_path(view: view_of(@item)), alert: "Someone else changed #{@item.name} just now. Check it and try again.", status: :see_other
    end

    def load_stats
      @picks = User.where(prize_key: @item.key).count
      @orders = Order.where(prize_key: @item.key).group(:status).count
      load_option_counts
    end

    # For the link to the options page: how many groups and choices, and how many orders ever held one. Counts only.
    def load_option_counts
      groups = ShopOptionGroup.where(shop_item_id: @item.id)
      @option_counts = { groups: groups.count, options: ShopOption.where(shop_option_group_id: groups.select(:id)).count,
                         orders: OrderOptionSelection.where(shop_option_group_id: groups.select(:id)).distinct.count(:order_id) }
    end

    # Saves the item and runs the block (which writes the audit row) in one transaction, so the change and its trail commit or
    # roll back together. False when the item is invalid.
    def save_item
      ShopItem.transaction do
        raise ActiveRecord::Rollback unless @item.save

        yield
        true
      end
    end

    # The audit row for an edit: which fields changed and the coin price (and the sale's old price) before and after. Returns the changed field names.
    def audit_update
      saved = @item.saved_changes
      changed = saved.keys - PICTURE_COLUMNS - %w[updated_at lock_version]
      # A picture's bytes may be in the row or in R2 (then only the key changes): either way the trail says "picture", and never carries a key.
      changed << "picture" if saved.keys.intersect?(%w[image_sha256 image_storage_key])
      return changed if changed.empty?

      details = { changed: changed.join(" ") }
      details.merge!(coins_before: saved["coins"].first, coins_after: saved["coins"].last) if saved.key?("coins")
      details.merge!(was_coins_before: saved["was_coins"].first, was_coins_after: saved["was_coins"].last) if saved.key?("was_coins")
      audit("shop_item_updated", **details)
      changed
    end

    # The old price of an item added already on sale, for its "created" row; nothing when it is not on sale.
    def created_sale = @item.on_sale? ? { was_coins: @item.was_coins } : {}

    # Only field names, coin prices and flags: nothing about a person.
    def audit(action, **metadata)
      AdminAudit.record!(actor: current_user, action: action, subject: @item, metadata: metadata)
    end
  end
end
