# What the two staff controllers for an item's options (Admin::ShopOptionGroupsController, Admin::ShopOptionsController) share: the item named in
# the path (the free sticker has no options), the page they both render, the stale-form message, one audit call and the usual ways a form is wrong.
# Plans: plans/shop-options.md, section 7.
module AdminShopOptionScoped
  extend ActiveSupport::Concern

  included do
    before_action :set_item
    rescue_from ActionController::ParameterMissing, with: :incomplete_form
  end

  private

  def set_item
    @item = ShopItem.find_by!(key: params[:key])
    redirect_to admin_edit_shop_item_path(@item.key), alert: "The free sticker has no options.", status: :see_other if @item.free_signup?
  end

  def options_page(anchor = nil) = admin_shop_item_options_path(@item.key, anchor: anchor)

  # What the index page shows: every group with its choices, and how many orders ever used each (one query each, so a long list costs no more).
  # `@invalid` is a record that was just refused: its messages are shown at the top and its form keeps what was typed.
  def load_page
    @groups = @item.option_groups.includes(:options).to_a
    @active_groups, @archived_groups = @groups.partition(&:active)
    uses = OrderOptionSelection.where(shop_option_group_id: @groups.map(&:id))
    @group_uses = uses.group(:shop_option_group_id).distinct.count(:order_id)
    @option_uses = uses.group(:shop_option_id).distinct.count(:order_id)
    @orders_with_choices = uses.distinct.count(:order_id)
    @flag_on = Features.enabled?(:shop_options)
    @new_group ||= ShopOptionGroup.new(shop_item_id: @item.id, position: next_position(@groups.map(&:position)))
  end

  # A refused edit of an existing group or choice: the page comes back (422) with the message, and that row's fields hold what was typed (the saved
  # values stay in `label_was`, so the row still names what is stored). `record` is the refused record, `attributes` what the form sent.
  def render_refused_edit(record, attributes)
    load_page
    row = if record.is_a?(ShopOption)
            @groups.flat_map(&:options).find { |option| option.id == record.id }
          else
            @groups.find { |group| group.id == record.id }
          end
    return redirect_to(options_page, alert: problems(record), status: :see_other) unless row

    row.assign_attributes(attributes)
    record.errors.each { |error| row.errors.add(error.attribute, error.message) }
    @invalid = row
    @invalid_group = row.is_a?(ShopOption) ? @groups.find { |group| group.id == row.shop_option_group_id } : nil
    render "admin/shop_option_groups/index", status: :unprocessable_content
  end

  # A new row goes last unless staff say otherwise.
  def next_position(positions) = positions.empty? ? 0 : positions.max + 1

  def render_page(status: :unprocessable_content)
    load_page
    render "admin/shop_option_groups/index", status: status
  end

  # The form's lock_version is what makes a second admin's save over the same row a refusal. Anything that is not a number cannot match the row either.
  def apply_lock_version(record, raw) = (record.lock_version = raw if raw.is_a?(String) && raw.present?)

  def stale!(label)
    redirect_to options_page, alert: "Someone else changed #{label} while you were editing. The page now shows their version: make your change again.", status: :see_other
  end

  def incomplete_form
    redirect_to options_page, alert: "That form was incomplete, so nothing was saved. Please try again.", status: :see_other
  end

  # Saves, then runs the block (which writes the audit row) in one transaction, so the change and its trail commit or roll back together.
  # False when the record is invalid or another admin added the same key or label a moment earlier (the unique indexes say so).
  def save_and_audit(record)
    record.class.transaction do
      raise ActiveRecord::Rollback unless record.save

      yield
      true
    end
  rescue ActiveRecord::RecordNotUnique
    record.errors.add(:base, "That key or label was just used by someone else. Reload the page and try again.")
    false
  end

  # Only keys, field names, numbers and flags: never a label (a label is free text, and an audit row holds none).
  def audit(action, subject, **metadata)
    AdminAudit.record!(actor: current_user, action: action, subject: subject, metadata: { shop_item_key: @item.key }.merge(metadata))
  end

  # Field names that changed, from the saved record.
  def changed_fields(record, *names) = (record.saved_changes.keys & names.map(&:to_s))

  def problems(record) = record.errors.full_messages.to_sentence
end
