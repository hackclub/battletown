module Shop
  module Options
    # Turns a request's picks into the choices an order will hold, strictly and from fresh rows (never the per-request catalogue copy), so what is
    # priced is what is charged. It must run inside a transaction (the caller holds the user's row lock): the options chosen are locked FOR SHARE,
    # so a staff archive or price edit waits until the order has committed, and what is read here is what is saved.
    #
    # Nothing is silently dropped: an unknown or archived group, an unknown or archived option, a missing required group each raise a friendly
    # Shop::OptionsError and nothing is written. Picks are { group key => option key }, and "" means "no choice" for that group.
    #
    # Two modes, told apart by `current_lines`:
    # - a purchase (nil): a required group must have a choice, and a group left out is no choice.
    # - a change (the order's current lines, possibly []): a group left out stays as it is, a required group that already holds a pick cannot be
    #   cleared, a pick the order already holds may be kept even if staff archived it since (at its original price), a group that is no longer
    #   offered keeps whatever the order holds in it, and a required group the order never had a pick in stays as it is unless something is chosen.
    #
    #   Resolver.call(item_key: "tshirt", picks: { "colour" => "red" })                    # => Resolution
    #   Resolver.call(item_key: "tshirt", picks: picks, current_lines: order.option_lines)  # a change
    class Resolver
      def self.call(...) = new(...).call

      def initialize(item_key:, picks:, current_lines: nil)
        @item_key = item_key.to_s
        @picks = picks
        @change = !current_lines.nil?
        @held = (current_lines || []).index_by(&:group_key)
      end

      def call
        raise ArgumentError, "Shop::Options::Resolver needs an open transaction (it locks the options it prices)" unless ShopOption.connection.transaction_open?

        groups = load_groups
        raise OptionsChanged if (@held.keys - groups.map(&:key)).any? # the catalogue the order's picks came from is gone: never guess
        refuse_unoffered_groups!(groups)
        entries = groups.filter_map { |group| entry_for(group) }
        lock_new_picks(entries)
        lines = entries.map { |entry| line_for(entry) }
        Resolution.new(lines: lines.freeze, options_total: lines.sum(&:coins_delta))
      end

      private

      # What one group will hold: the option row read now (a new pick is re-read under lock before it is priced), the line the order holds in it
      # (nil on a purchase) and whether it is simply kept.
      Entry = Struct.new(:group, :option, :held, :kept, keyword_init: true)

      def flag? = Features.enabled?(:shop_options)

      # Every group of the item, archived ones too (a held pick may sit in a group that is no longer offered), in staff order. None while the flag is off.
      def load_groups
        return [] unless flag?

        ShopOptionGroup.joins(:shop_item).where(shop_items: { key: @item_key }).includes(:options).in_order.to_a
      end

      def refuse_unoffered_groups!(groups)
        offered = groups.select(&:offered?).map(&:key)
        stray = @picks.keys - offered
        # While the flag is off the feature is invisible: a leftover empty field is no choice at all, a real pick is refused.
        stray = stray.select { |key| @picks[key].present? } unless flag?
        raise OptionGroupUnknown if stray.any?
      end

      def entry_for(group)
        held = @held[group.key]
        return (keep(group, held) if held) unless group.offered?

        picked = @picks[group.key]
        return (keep(group, held) if held) if picked.nil? && @change
        raise OptionRequired, group.label if picked.blank? && group.required? && (!@change || held)
        return nil if picked.blank?

        option = group.options.find { |candidate| candidate.key == picked } or raise OptionUnknown
        return Entry.new(group: group, option: option, held: held, kept: true) if held&.option_key == option.key

        raise OptionUnavailable, option.label unless option.active?

        Entry.new(group: group, option: option, held: held, kept: false)
      end

      # A pick the order holds that this request leaves alone: a group left out of a change, or one that is no longer offered.
      def keep(group, held) = Entry.new(group: group, option: option_row(group, held), held: held, kept: true)

      # The option a held line names, found by key in its group (keys never change and an option an order used is never deleted).
      def option_row(group, held)
        group.options.find { |candidate| candidate.key == held.option_key } or raise OptionsChanged
      end

      # New picks are locked FOR SHARE in ascending id, all in one statement (two buyers never deadlock, and share locks do not conflict with each
      # other), so an archive or a price edit that slipped in since the groups were read is seen: the price used is the price locked.
      def lock_new_picks(entries)
        ids = entries.reject(&:kept).map { |entry| entry.option.id }.sort
        @locked = ids.empty? ? {} : ShopOption.without_content.where(id: ids).order(:id).lock("FOR SHARE").index_by(&:id)
      end

      def line_for(entry)
        group = entry.group
        return held_line(entry) if entry.kept

        locked = @locked[entry.option.id] or raise OptionsChanged
        raise OptionUnavailable, locked.label unless locked.active?

        Line.new(group_id: group.id, group_key: group.key, group_label: group.label, group_position: group.position, option_id: locked.id,
                 option_key: locked.key, option_label: locked.label, coins_delta: locked.coins_delta, kept: false)
      end

      def held_line(entry)
        held = entry.held
        Line.new(group_id: entry.group.id, group_key: held.group_key, group_label: held.group_label, group_position: entry.group.position,
                 option_id: entry.option.id, option_key: held.option_key, option_label: held.option_label, coins_delta: held.coins_delta, kept: true)
      end
    end
  end
end
