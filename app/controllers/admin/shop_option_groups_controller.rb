module Admin
  # The option groups of one shop item ("Colour", "Size") for staff, at /admin/shop/:key/options: one page with every group and its choices
  # (the choices are edited by Admin::ShopOptionsController, on the same page), plus add, edit, archive, restore and delete for the groups
  # (plans/shop-options.md, section 7). Everything about the choices is staff's to set: labels, order, "players must choose one", the extra
  # coins, archive and restore.
  #
  # Edits after orders exist are archive and add only: a group no order ever used may be deleted, one that was used never (the database refuses
  # it too: ON DELETE RESTRICT). Keys are set once. Renaming a label never changes an order, which keeps its own copy. Two admins saving the same
  # group are caught by `lock_version`. Every change writes an audit row in the same transaction (keys, field names and numbers: never a label).
  class ShopOptionGroupsController < BaseController
    include AdminShopOptionScoped

    before_action :set_group, only: %i[update archive restore destroy]

    def index
      load_page
    end

    def create
      @invalid = ShopOptionGroup.new(create_params.merge(shop_item: @item))
      if save_and_audit(@invalid) { audit("shop_option_group_created", @invalid, group_key: @invalid.key, required: @invalid.required) }
        redirect_to options_page("group-#{@invalid.key}"), notice: "Added the group #{@invalid.label}. Now add its choices.", status: :see_other
      else
        @new_group = @invalid
        render_page
      end
    end

    def update
      @group.assign_attributes(update_params)
      changed = []
      if save_and_audit(@group) { changed = changed_fields(@group, :label, :position, :required).tap { |fields| audit_update(fields) } }
        redirect_to options_page("group-#{@group.key}"), status: :see_other,
                    notice: (changed.any? ? "Saved #{@group.label}." : "Nothing to change on #{@group.label}.")
      else
        redirect_to options_page("group-#{@group.key}"), alert: "#{@group.label_was} was not saved: #{problems(@group)}", status: :see_other
      end
    rescue ActiveRecord::StaleObjectError, ActiveModel::RangeError # an absurd lock_version cannot match the row either
      stale!(@group.label_was)
    end

    def archive
      set_active(false, "shop_option_group_archived", "Archived %s. Players no longer see it; orders already made keep their choices.")
    end

    def restore
      set_active(true, "shop_option_group_restored", "Restored %s. Players see it again (with its active choices).")
    end

    def destroy
      destroyed = false
      ShopOptionGroup.transaction do
        destroyed = @group.destroy
        raise ActiveRecord::Rollback unless destroyed

        audit("shop_option_group_deleted", @group, group_key: @group.key)
      end
      return redirect_to(options_page, notice: "Deleted the group #{@group.label} and its choices.", status: :see_other) if destroyed

      redirect_to options_page("group-#{@group.key}"), alert: problems(@group), status: :see_other
    rescue ActiveRecord::InvalidForeignKey # an order picked from it a moment after the check: the database kept the history
      redirect_to options_page("group-#{@group.key}"), alert: "An order just used #{@group.label}, so it can't be deleted. Archive it instead.", status: :see_other
    end

    private

    def set_group = @group = @item.option_groups.find_by!(key: params[:group_key])

    def create_params
      fields = params.expect(shop_option_group: %i[key label position required]).to_h.symbolize_keys
      fields[:key] = fields[:key].to_s.strip
      fields[:required] = cast_boolean(fields[:required])
      fields[:position] = next_position(@item.option_groups.pluck(:position)) if fields[:position].blank?
      fields
    end

    def update_params
      fields = params.expect(shop_option_group: %i[label position required lock_version]).to_h.symbolize_keys
      fields[:required] = cast_boolean(fields[:required]) if fields.key?(:required)
      fields.delete(:position) if fields[:position].blank?
      fields.delete(:lock_version) unless fields[:lock_version].is_a?(String) && fields[:lock_version].present?
      fields
    end

    def cast_boolean(value) = ActiveModel::Type::Boolean.new.cast(value) || false

    def audit_update(fields)
      return if fields.empty?

      audit("shop_option_group_updated", @group, group_key: @group.key, changed: fields.join(" "))
    end

    def set_active(value, action, notice)
      return redirect_to(options_page("group-#{@group.key}"), notice: "#{@group.label} was already #{value ? 'in use' : 'archived'}.", status: :see_other) if @group.active == value

      apply_lock_version(@group, params[:lock_version])
      @group.active = value
      if save_and_audit(@group) { audit(action, @group, group_key: @group.key) }
        redirect_to options_page("group-#{@group.key}"), notice: format(notice, @group.label), status: :see_other
      else
        redirect_to options_page("group-#{@group.key}"), alert: "#{@group.label_was} was not changed: #{problems(@group)}", status: :see_other
      end
    rescue ActiveRecord::StaleObjectError, ActiveModel::RangeError
      stale!(@group.label_was)
    end
  end
end
