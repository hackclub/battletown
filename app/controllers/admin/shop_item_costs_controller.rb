module Admin
  # What a shop item costs Hack Club, for staff, on the item's edit page (/admin/shop/:key/edit, "Cost to Hack Club"; config/shop_costs.yml):
  # the landed cost per region in US dollars, where it was priced and a note, where a posted item can't be sent (and the optional "only sent to"
  # list), and whether it is
  # a higher-value item. "Use the suggested price" sets the coin price to the blended cost at the item's dollars-an-hour target.
  #
  # Costs are prices, not history: a row is replaced or removed freely (an order keeps its own copy). Every save writes one audit row in the
  # same transaction: the regions that changed, the blend before and after, whether the countries or the tier changed (never a store or note).
  class ShopItemCostsController < BaseController
    before_action :set_item

    def update
      before = ShopItems::Costs.blend(@item)
      changed = []
      ShopItem.transaction do
        changed = save_costs
        fields = params.fetch(:shop_item, {})
        @item.ships_to_text = fields[:ships_to_text].to_s if fields.key?(:ships_to_text) # a field the form did not send is left as it is
        @item.blocked_countries_text = fields[:blocked_countries_text].to_s if fields.key?(:blocked_countries_text)
        @item.higher_value = ActiveModel::Type::Boolean.new.cast(fields[:higher_value]) == true if fields.key?(:higher_value)
        raise ActiveRecord::Rollback unless @item.errors.empty? && @item.save

        record(changed, before) if changed.any? || @item.saved_changes.keys.intersect?(%w[ships_to blocked_countries higher_value])
      end
      return refuse if @item.errors.any?

      redirect_to admin_edit_shop_item_path(@item.key, anchor: "costs-heading"), notice: "Saved the costs of #{@item.name}.", status: :see_other
    end

    # Sets the price to the suggested one. `expected` is the suggestion the page showed: if the costs changed since, nothing happens.
    def apply_price
      suggested = ShopItems::Costs.suggested_coins(@item)
      if suggested.nil? || params[:expected].to_s != suggested.to_s
        return redirect_to admin_edit_shop_item_path(@item.key, anchor: "costs-heading"), alert: "The suggested price changed while the page was open. Check it and try again.", status: :see_other
      end

      before = @item.coins
      ShopItem.transaction do
        @item.update!(coins: suggested)
        AdminAudit.record!(actor: current_user, action: "shop_item_price_applied", subject: @item, metadata: { coins_before: before, coins_after: suggested })
      end
      redirect_to admin_edit_shop_item_path(@item.key, anchor: "costs-heading"), notice: "#{@item.name} now costs #{helpers.pluralize(suggested, 'coin')} (was #{before}).", status: :see_other
    rescue ActiveRecord::StaleObjectError
      redirect_to admin_edit_shop_item_path(@item.key), alert: "Someone else changed #{@item.name} just now. Check it and try again.", status: :see_other
    end

    private

    def set_item = @item = ShopItem.without_content.find_by!(key: params[:key])

    # One row per region from `costs[REGION][dollars|store|note]`: a blank cost removes the region's row. Returns the regions that
    # changed. A cost that is not a dollar amount is an error on the item (nothing is saved).
    def save_costs
      rows = @item.costs.index_by(&:region)
      fields = params.fetch(:costs, {})
      ShopItems::Costs::Config.current.regions.filter_map do |region|
        given = fields[region] || {}
        cents = dollars_to_cents(given[:dollars])
        row = rows[region]
        if cents == :blank
          row&.destroy!
          next row && region
        end
        next @item.errors.add(:base, "The #{region} cost must be a dollar amount, like 84.99") && nil if cents.nil?

        row ||= @item.costs.build(region: region)
        row.assign_attributes(cost_cents: cents, store: given[:store], note: given[:note])
        next unless row.changed?

        row.save || (@item.errors.add(:base, "#{region}: #{row.errors.full_messages.to_sentence}") && nil)
        region
      end
    end

    # "84.99", "$84.99", "1,102" or "85" to cents; :blank for an empty field, nil for anything else.
    def dollars_to_cents(text)
      clean = text.to_s.delete("$, ").strip
      return :blank if clean.empty?
      return unless clean.match?(/\A\d{1,5}(\.\d{1,2})?\z/)

      (BigDecimal(clean) * 100).to_i
    end

    def record(regions, before)
      ships_to_changed = @item.saved_changes.key?("ships_to")
      blocked_changed = @item.saved_changes.key?("blocked_countries")
      after = ShopItems::Costs.blend(@item, costs: @item.costs.reload.to_a)
      AdminAudit.record!(actor: current_user, action: "shop_item_costs_updated", subject: @item,
                         metadata: { regions: regions.join(" "), blend_before_cents: before&.cents, blend_after_cents: after&.cents,
                                     ships_to_changed: ships_to_changed, blocked_changed: blocked_changed, higher_value: @item.higher_value })
    end

    # What rides back in the cookie session (4 KB, counted in bytes): the notes are left out, the numbers and names are cut, and the free text shares what is
    # left of TypedFlash::BUDGET, so a long (or multibyte) paste cannot overflow it.
    def typed_params
      costs = params.fetch(:costs, {}).to_unsafe_h
      regions = ShopItems::Costs::Config.current.regions.first(12)
      kept = nil
      [ 24, 0 ].each do |store_max|
        kept = regions.to_h do |region|
          row = costs[region]
          [ region, row.is_a?(Hash) ? { "dollars" => TypedFlash.bytes(row["dollars"], 12), "store" => TypedFlash.bytes(row["store"], store_max) } : {} ]
        end
        break if kept.to_json.bytesize <= 600
      end
      item = params.fetch(:shop_item, {}).to_unsafe_h
      room = [ TypedFlash::BUDGET - kept.to_json.bytesize - 120, 0 ].max
      texts = %w[ships_to_text blocked_countries_text].index_with { |name| TypedFlash.bytes(item[name], room / 2) }
      { "costs" => kept, "shop_item" => texts.merge("higher_value" => TypedFlash.bytes(item["higher_value"], 10)) }
    end

    def refuse
      flash[:typed] = typed_params
      redirect_to admin_edit_shop_item_path(@item.key, anchor: "costs-heading"), alert: "The costs were not saved. #{@item.errors.full_messages.to_sentence}", status: :see_other
    end
  end
end
