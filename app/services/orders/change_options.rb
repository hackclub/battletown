module Orders
  # Changes the choices (colour, size) on an order that has not been sent, for the buyer (while `requested`) or for staff (while `requested` or
  # `on_hold`): plans/shop-options.md, section 4. Options can change the price, so the difference is settled through the coin ledger in the same
  # transaction as the change: a dearer total is one more debit (the buyer needs the coins and must be able to spend), a cheaper one is a refund of
  # the difference, and `orders.coins` becomes the new total, so a later cancel or refund returns exactly what is held. Nothing is restocked: there
  # is no stock.
  #
  #   Orders::ChangeOptions.call(order: order, by: current_user, as: :buyer, options: { "colour" => "red" }, expected_revision: order.options_revision)
  #
  # `options` is the parsed { group key => option key } the person wants ("" clears an optional group; a group left out stays as it is, so a stale
  # form never silently clears a pick). `expected_revision` is the order's `options_revision` the form was made from, and `expected_coins` the new
  # total it showed (nil skips that check). A staff change that costs the buyer more also needs `confirm_extra: true`: the buyer pays without acting.
  #
  # Same row lock order as every transition: the owner's row, then the order's (CONTRACT, "Row lock order"), then the options chosen FOR SHARE (Shop::Options::Resolver),
  # so a change racing a cancel, a ship or another change is serialised, and the status is read after the locks are held. Asking for what the order
  # already holds changes nothing and returns :unchanged (a double submit or a retry is harmless, and is checked before `expected_revision`).
  #
  # Raises Orders::NotAllowed (wrong person, wrong status, flag off), Orders::Invalid (note, missing tick), any Shop::OptionsError (including
  # OptionsChanged for a stale revision), Shop::PriceChanged, Shop::InsufficientCoins, Shop::NotVerified, Shop::NotEligible and Shop::NeedsRecheck: all friendly.
  class ChangeOptions
    AUDIT_MORE = " +9 more".freeze # the room kept for the tail of a shortened list in the audit row
    PRICE_MOVED = "The price of these choices changed. Check the new total and try again.".freeze # not the purchase wording ("place the order again"): nothing is being ordered

    def self.call(...) = new(...).call

    def initialize(order:, by:, options:, expected_revision:, as: nil, expected_coins: nil, confirm_extra: false, note: nil)
      @order = order
      @by = by
      @actor = (as || (by&.admin? ? :staff : :buyer)).to_s
      @picks = Shop::Options.parse(options)
      @expected_revision = whole_number(expected_revision)
      @expected_coins = expected_coins.nil? ? nil : (whole_number(expected_coins) || -1) # a value that is not a number never matches: refused
      @confirm_extra = confirm_extra == true || confirm_extra.to_s.in?(%w[1 true on yes])
      @note = note.to_s.squish.presence
    end

    def call
      authorize!
      result = nil
      User.find(@order.user_id).with_lock do
        @order.lock!
        result = perform
      end
      announce(result)
      result
    end

    private

    def staff? = @actor == "staff"

    # A form field is a string; anything that is not a whole number is nil (a stale or tampered form is refused, never a 500).
    def whole_number(value) = value.is_a?(Integer) || value.is_a?(String) ? Integer(value.to_s, 10, exception: false) : nil

    def authorize!
      raise NotAllowed, "That can't be done to this order." unless StateMachine::ACTORS.include?(@actor)
      raise NotAllowed, "Only an admin can do that." if staff? && !@by&.admin?
      raise NotAllowed, "That can't be done to this order." if !staff? && @by&.id != @order.user_id
      raise NotAllowed, "That can't be done to this order." if @order.signup_sticker?
    end

    def perform
      raise NotAllowed, "The choices on this order can't be changed any more." unless StateMachine.options_changeable?(@order.status, @actor)
      raise NotAllowed, "Choices can't be changed right now." unless Features.enabled?(:shop_options)
      raise NotAllowed, "That item isn't in the armoury any more." unless @order.prize

      held = @order.current_option_selections.to_a
      choices = Shop::Options::Resolver.call(item_key: @order.prize_key, picks: @picks, current_lines: @order.option_lines)
      return Result.new(order: @order, event: nil, outcome: :unchanged) if choices.signature == @order.current_signature

      # The compare-and-set: the form was made from the order as it was at this revision.
      raise Shop::OptionsChanged unless @expected_revision == @order.options_revision

      base = @order.base_coins || @order.coins
      total = choices.total_for(base)
      raise Shop::PriceChanged, PRICE_MOVED if @expected_coins && @expected_coins != total

      difference = total - @order.coins
      raise Invalid, "Tick the box to confirm the extra charge of #{difference} coins." if staff? && difference.positive? && !@confirm_extra

      note = checked_note
      revision = @order.options_revision + 1
      settle(difference, revision)
      write(choices, held, base, total, revision)
      # A dearer choice can cost Hack Club more (ShopOption#extra_cost_cents). This re-costs the whole order from today's costs (the item's and every
      # current choice's, changed or not), even where staff already recorded what they paid (Orders::RecordPaid allows it on a waiting order): the
      # expected cost then describes the order as it now is, so the paid-vs-expected gap on spend and the CSV moves with it.
      CostSnapshot.call(@order)
      event = OrderEvent.create!(order: @order, actor: (@by if staff?), actor_kind: @actor, action: "options_changed", from_status: @order.status,
                                 to_status: @order.status, options_revision: revision, coins_change: difference, note: note)
      audit(choices, held, difference, total)
      Result.new(order: @order, event: event, outcome: :done)
    end

    # The price difference through the ledger. A refund of the difference is always allowed (as a cancel is); an extra charge needs a buyer who can
    # spend and has the coins. The key is the order and the revision, so a replay of the same change is not a second charge, and it is not the key of
    # the one refund a cancel pays out.
    def settle(difference, revision)
      return if difference.zero?

      buyer = User.find(@order.user_id)
      key = "shop:options:#{@order.id}:#{revision}"
      if difference.positive?
        check_can_pay!(buyer, difference)
        Coins::Ledger.debit(user: buyer, amount: difference, kind: "purchase", reference: @order, idempotency_key: key,
                            created_by: staff? ? "staff" : "shop", note: "options")
      else
        Coins::Ledger.credit(user: buyer, amount: -difference, kind: "refund", reference: @order, idempotency_key: key,
                             created_by: staff? ? "staff" : "shop", note: "options")
      end
    rescue Coins::InsufficientBalance
      raise short_of_coins(difference)
    end

    def check_can_pay!(buyer, difference)
      Shop::Spendable.check!(buyer)
      balance = Shop::Spendable.balance(buyer)
      raise short_of_coins(difference - balance) if balance < difference
    rescue Shop::NotVerified, Shop::NotEligible, Shop::NeedsRecheck
      raise unless staff?

      raise Invalid, "The buyer can't spend coins yet, so a dearer choice can't be made."
    end

    def short_of_coins(missing)
      return Shop::InsufficientCoins.new("The buyer doesn't have enough spendable coins for that change.") if staff?

      Shop::InsufficientCoins.new("You don't have enough coins for that change. You need #{[ missing, 1 ].max} more.")
    end

    # The replaced rows are stamped BEFORE the new ones are written (one current row per group is a database rule). An unchanged group is left alone,
    # so what the buyer agreed to there keeps its price whatever staff did to the option since.
    def write(choices, held, base, total, revision)
      fresh = choices.lines.reject(&:kept?)
      untouched = choices.lines.select(&:kept?).map(&:group_key)
      OrderOptionSelection.supersede!(held.reject { |row| untouched.include?(row.group_key) }.map(&:id), revision)
      fresh.each { |line| line.selection_for(@order, revision).save! }
      @order.update!(coins: total, base_coins: base, options_revision: revision)
      @order.association(:current_option_selections).reset # the caller's order shows the new choices straight away
      @order.association(:option_selections).reset
    rescue ActiveRecord::InvalidForeignKey
      raise Shop::OptionsChanged
    rescue ActiveRecord::RecordInvalid => error
      raise Invalid, error.record.errors.full_messages.to_sentence
    end

    def checked_note
      return nil unless @note && staff?

      raise Invalid, "Keep the note to #{Config.current.note_max} characters." if @note.length > Config.current.note_max
      raise Invalid, "Notes can't have control characters." if @note.match?(/[[:cntrl:]]/)

      @note
    end

    # Group KEYS only (lowercase words), never a label, and no note: the trail holds ids, codes and numbers.
    def audit(choices, held, difference, total)
      return unless staff?

      after = choices.lines.to_h { |line| [ line.group_key, line.option_key ] }
      before = held.to_h { |row| [ row.group_key, row.option_key ] }
      changed = (before.keys | after.keys).select { |group| before[group] != after[group] }.sort
      AdminAudit.record!(actor: @by, action: "order_options_changed", subject: @order,
                         metadata: { order_id: @order.id, options_revision: @order.options_revision, coins_before: total - difference, coins_after: total,
                                     coins_change: difference, groups_changed_count: changed.size, groups_changed: audit_keys(changed) })
    end

    # The keys that fit in one audit string, then "+N more": an item can have six groups with 40-character keys, which is longer than an audit string may
    # be, and a refused audit row would roll the whole change back as a 500. The count above says how many there were; each key is checked with the
    # audit's own rules (length, and not looking like a phone number), so no mix of keys can ever make the row invalid.
    def audit_keys(keys)
      room = AdminAudit::Metadata::MAX_STRING - AUDIT_MORE.length
      shown = keys.take_while.with_index { |_, index| audit_string_ok?(keys.first(index + 1).join(" "), room) }
      rest = keys.size - shown.size
      rest.zero? ? shown.join(" ") : "#{shown.join(' ')} +#{rest} more".strip
    end

    def audit_string_ok?(text, room) = text.length <= room && AdminAudit::Metadata.string_problems("groups_changed", text).empty?

    def announce(result)
      Analytics::Product.order_options_changed(@order, @actor, result.event.coins_change) if result.changed?
    end
  end
end
