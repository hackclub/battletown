module Admin
  # The choices inside one option group ("Black", "Red" in Colour), for staff: add, edit (label, extra coins, position), archive, restore and
  # delete, all on the page Admin::ShopOptionGroupsController renders (plans/shop-options.md, section 7). A choice may add coins to the item's
  # price (0 or more, never a discount); orders already made keep the price and the words they were made with. A choice no order ever used may be
  # deleted; one that was used only archived. Same rules and the same audit as the groups: keys are set once, lock_version catches two admins,
  # and the audit row holds keys, field names and numbers, never a label.
  #
  # Staff also set, per choice: the extra cost to Hack Club in US dollars (stored as cents; staff only), the extra coins before a sale (shown struck
  # through while the sale lasts) and a picture. The picture goes through the same safe re-encode as an item's (ShipImages::Processor with
  # ShopItems::Config), on the same two forms; with the flag `r2_storage` on it is PUT to R2 in `apply_picture`, before the save transaction, and an
  # object the save did not use is queued for deletion in the `ensure`. The audit says "picture", never an object key.
  class ShopOptionsController < BaseController
    include AdminShopOptionScoped

    before_action :set_group
    before_action :set_option, only: %i[update archive restore move destroy]

    def create
      @invalid = ShopOption.new(create_params.merge(group: @group))
      problem = apply_picture(@invalid)
      if problem.nil? && save_and_audit(@invalid) { audit("shop_option_created", @invalid, **created_details(@invalid)) }
        redirect_to options_page("group-#{@group.key}"), notice: "Added #{@invalid.label} to #{@group.label}.", status: :see_other
      else
        report(@invalid, problem)
        @invalid_group = @group
        render_page
      end
    ensure
      ImageStore::Staging.finish!(@invalid&.r2_staged_keys)
    end

    def update
      @option = ShopOption.find(@option.id) if picture_change? # writing a picture needs the whole row; the lists leave the bytes out
      @option.assign_attributes(update_params)
      problem = apply_picture(@option)
      changed = []
      if problem.nil? && save_and_audit(@option) { changed = audit_update }
        redirect_to options_page("group-#{@group.key}"), status: :see_other,
                    notice: (changed.any? ? "Saved #{@option.label}." : "Nothing to change on #{@option.label}.")
      else
        report(@option, problem)
        render_refused_edit(@option, update_params)
      end
    rescue ActiveRecord::StaleObjectError, ActiveModel::RangeError
      stale!(@option.label_was)
    ensure
      ImageStore::Staging.finish!(@option&.r2_staged_keys)
    end

    def archive
      set_active(false, "shop_option_archived", "Archived %s. Players can't pick it any more; orders that hold it keep it.")
    end

    def restore
      set_active(true, "shop_option_restored", "Restored %s. Players can pick it again.")
    end

    # Up or down one place in the table. The button names the row it was drawn beside and carries both rows' lock_versions, so a page that is out of date
    # (somebody moved, added or removed a choice) is refused like any stale edit instead of swapping with a different row. Positions are renumbered from 0 in
    # the order shown, which also settles choices that shared a number; the group row is locked so two moves in one group queue up.
    def move
      direction = params[:direction].to_s.presence_in(%w[up down]) or return incomplete_form
      before = @option.position
      ShopOption.transaction do
        @group.lock!
        rows = @group.options.reload.to_a
        swap_with_neighbour(rows, direction)
        audit("shop_option_updated", @option, group_key: @group.key, option_key: @option.key, changed: "position", direction: direction,
                                              position_before: before, position_after: @option.reload.position)
      end
      redirect_to options_page("option-#{@group.key}-#{@option.key}"), notice: "Moved #{@option.label} #{direction}.", status: :see_other
    rescue ActiveRecord::StaleObjectError, ActiveModel::RangeError
      stale!(@option.label_was)
    end

    def destroy
      destroyed = false
      ShopOption.transaction do
        destroyed = @option.destroy
        raise ActiveRecord::Rollback unless destroyed

        audit("shop_option_deleted", @option, group_key: @group.key, option_key: @option.key)
      end
      return redirect_to(options_page("group-#{@group.key}"), notice: "Deleted #{@option.label}.", status: :see_other) if destroyed

      redirect_to options_page("group-#{@group.key}"), alert: problems(@option), status: :see_other
    rescue ActiveRecord::InvalidForeignKey # an order picked it a moment after the check: the database kept the history
      redirect_to options_page("group-#{@group.key}"), alert: "An order just used #{@option.label}, so it can't be deleted. Archive it instead.", status: :see_other
    end

    private

    def set_group = @group = @item.option_groups.find_by!(key: params[:group_key])

    def set_option = @option = @group.options.find_by!(key: params[:option_key])

    def create_params
      fields = params.expect(shop_option: %i[key label coins_delta position extra_cost_usd was_coins_delta]).to_h.symbolize_keys
      fields[:key] = fields[:key].to_s.strip
      fields[:coins_delta] = 0 if fields[:coins_delta].blank?
      fields[:extra_cost_usd] = "0" if fields[:extra_cost_usd].blank?
      fields[:position] = next_position(@group.options.pluck(:position)) if fields[:position].blank?
      fields
    end

    def update_params
      fields = params.expect(shop_option: %i[label coins_delta position lock_version extra_cost_usd was_coins_delta]).to_h.symbolize_keys
      # A blank "extra coins" or "extra cost" on an edit is refused, not read as 0: clearing the box must never quietly drop a surcharge or a cost
      # (a new choice starts at 0). A blank "before the sale" means the choice is not on sale.
      fields.delete(:position) if fields[:position].blank?
      fields.delete(:lock_version) unless fields[:lock_version].is_a?(String) && fields[:lock_version].present?
      fields
    end

    # Whether the form asks to replace or remove the picture (then the row is read with its bytes, which writing a picture needs).
    def picture_change?
      fields = params[:shop_option]
      fields.respond_to?(:key?) && (fields[:image].present? || fields[:remove_image] == "1")
    end

    # The picture fields: a new upload replaces the picture, "Remove the picture" clears it. Returns the reason in words when the upload cannot be
    # used (nothing is saved then), nil otherwise. The same rules and words as an item's picture (Admin::ShopItemsController#apply_picture).
    def apply_picture(option)
      fields = params[:shop_option]
      return unless fields.respond_to?(:key?)

      upload = fields[:image]
      if upload.present?
        return "That wasn't a file we could read." unless upload.respond_to?(:tempfile)

        option.attach_image(ShipImages::Processor.call(upload, config: ShopItems::Config.current), actor: current_user)
      elsif fields[:remove_image] == "1" && option.image?
        option.remove_image
      end
      nil
    rescue ShipImages::Rejected => error
      error.message
    rescue ImageStore::Error => error
      ImageStore::Friendly.message(error, actor: current_user)
    end

    def report(option, problem)
      return unless problem

      option.valid?
      option.errors.add(:base, "The picture: #{problem}")
    end

    # The "created" row: keys, the amounts and whether it has a picture (the old surcharge only when it was added on sale).
    def created_details(option)
      details = { group_key: @group.key, option_key: option.key, coins_delta: option.coins_delta, extra_cost_cents: option.extra_cost_cents, picture: option.image? }
      option.was_coins_delta.nil? ? details : details.merge(was_coins_delta: option.was_coins_delta)
    end

    # The audit row for an edit: which fields changed, with the coins, the extra cost and the old surcharge before and after. A picture's bytes may
    # be in the row or in R2 (then only the key changes): either way the trail says "picture", and never carries a key. Returns the changed names.
    def audit_update
      saved = @option.saved_changes
      changed = changed_fields(@option, :label, :coins_delta, :position, :extra_cost_cents, :was_coins_delta)
      changed << "picture" if saved.keys.intersect?(%w[image_sha256 image_storage_key])
      return changed if changed.empty?

      details = { group_key: @group.key, option_key: @option.key, changed: changed.join(" ") }
      { "coins_delta" => "coins", "extra_cost_cents" => "extra_cost_cents", "was_coins_delta" => "was_coins_delta" }.each do |column, name|
        details.merge!("#{name}_before": saved[column].first, "#{name}_after": saved[column].last) if saved.key?(column)
      end
      audit("shop_option_updated", @option, **details)
      changed
    end

    # `rows` is the group's choices in the order shown, read under the group's lock. The neighbour must be the one the button was drawn beside, and both
    # rows must still be at the versions the page showed: anything else is a stale page.
    def swap_with_neighbour(rows, direction)
      index = rows.index { |row| row.id == @option.id }
      other = index && (direction == "up" ? index.positive? && rows[index - 1] : rows[index + 1])
      raise ActiveRecord::StaleObjectError unless other && other.key == params[:neighbour_key].to_s && both_versions_sent?

      mine = rows[index]
      rows[index], rows[rows.index(other)] = other, mine
      apply_lock_version(mine, params[:lock_version])
      apply_lock_version(other, params[:neighbour_lock_version])
      rows.each_with_index { |row, position| row.position = position }
      rows.select(&:changed?).each { |row| row.save!(validate: false) } # only the position (and the versions) changed: a label rule must not block a move
    end

    # A version that is not a plain number would read as 0 and match a row nobody has edited yet, so it is refused here.
    def both_versions_sent?
      [ params[:lock_version], params[:neighbour_lock_version] ].all? { |version| version.is_a?(String) && version.match?(/\A\d{1,9}\z/) }
    end

    def set_active(value, action, notice)
      return redirect_to(options_page("group-#{@group.key}"), notice: "#{@option.label} was already #{value ? 'offered' : 'archived'}.", status: :see_other) if @option.active == value

      apply_lock_version(@option, params[:lock_version])
      @option.active = value
      if save_and_audit(@option) { audit(action, @option, group_key: @group.key, option_key: @option.key) }
        redirect_to options_page("group-#{@group.key}"), notice: format(notice, @option.label), status: :see_other
      else
        redirect_to options_page("group-#{@group.key}"), alert: "#{@option.label_was} was not changed: #{problems(@option)}", status: :see_other
      end
    rescue ActiveRecord::StaleObjectError, ActiveModel::RangeError
      stale!(@option.label_was)
    end
  end
end
