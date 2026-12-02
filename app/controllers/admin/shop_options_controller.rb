module Admin
  # The choices inside one option group ("Black", "Red" in Colour), for staff: add, edit (label, extra coins, position), archive, restore and
  # delete, all on the page Admin::ShopOptionGroupsController renders (plans/shop-options.md, section 7). A choice may add coins to the item's
  # price (0 or more, never a discount); orders already made keep the price and the words they were made with. A choice no order ever used may be
  # deleted; one that was used only archived. Same rules and the same audit as the groups: keys are set once, lock_version catches two admins,
  # and the audit row holds keys, field names and numbers, never a label.
  class ShopOptionsController < BaseController
    include AdminShopOptionScoped

    before_action :set_group
    before_action :set_option, only: %i[update archive restore move destroy]

    def create
      @invalid = ShopOption.new(create_params.merge(group: @group))
      if save_and_audit(@invalid) { audit("shop_option_created", @invalid, group_key: @group.key, option_key: @invalid.key, coins_delta: @invalid.coins_delta) }
        redirect_to options_page("group-#{@group.key}"), notice: "Added #{@invalid.label} to #{@group.label}.", status: :see_other
      else
        @invalid_group = @group
        render_page
      end
    end

    def update
      @option.assign_attributes(update_params)
      changed = []
      if save_and_audit(@option) { changed = changed_fields(@option, :label, :coins_delta, :position).tap { |fields| audit_update(fields) } }
        redirect_to options_page("group-#{@group.key}"), status: :see_other,
                    notice: (changed.any? ? "Saved #{@option.label}." : "Nothing to change on #{@option.label}.")
      else
        redirect_to options_page("group-#{@group.key}"), alert: "#{@option.label_was} was not saved: #{problems(@option)}", status: :see_other
      end
    rescue ActiveRecord::StaleObjectError, ActiveModel::RangeError
      stale!(@option.label_was)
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
      fields = params.expect(shop_option: %i[key label coins_delta position]).to_h.symbolize_keys
      fields[:key] = fields[:key].to_s.strip
      fields[:coins_delta] = 0 if fields[:coins_delta].blank?
      fields[:position] = next_position(@group.options.pluck(:position)) if fields[:position].blank?
      fields
    end

    def update_params
      fields = params.expect(shop_option: %i[label coins_delta position lock_version]).to_h.symbolize_keys
      # A blank "extra coins" on an edit is refused, not read as 0: clearing the box must never quietly drop a surcharge (a new choice starts at 0).
      fields.delete(:position) if fields[:position].blank?
      fields.delete(:lock_version) unless fields[:lock_version].is_a?(String) && fields[:lock_version].present?
      fields
    end

    def audit_update(fields)
      return if fields.empty?

      details = { group_key: @group.key, option_key: @option.key, changed: fields.join(" ") }
      details.merge!(coins_before: @option.saved_changes["coins_delta"].first, coins_after: @option.saved_changes["coins_delta"].last) if fields.include?("coins_delta")
      audit("shop_option_updated", @option, **details)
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
