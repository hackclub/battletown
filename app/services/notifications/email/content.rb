module Notifications
  module Email
    # The facts a template needs for one outbox row, built at send time (nothing is stored). Same rule as the Slack text
    # (Message): nil means "do not send", the thing the email is about is gone or no longer true (a ship that is not in
    # the expected state). Values are plain, one line and shortened; the templates escape them for HTML.
    module Content
      module_function

      def build(row, user)
        case row.kind
        when "ship_approved" then ship_approved(row, user)
        when "ship_rejected" then ship_rejected(row, user)
        when "ship_changes_needed" then ship_changes_needed(row, user)
        when "returning_nudge" then returning_nudge(row, user)
        when "order_shipped" then order_shipped(row, user)
        end
      end

      # The same test as the Slack nudge (Message): only while the returning flag is on, the idle period it was queued for is
      # still the current one and the person has not already coded today. Its facts (the boost length, the dashboard link)
      # are the Slack message's own.
      def returning_nudge(row, user)
        Message.values_for(row, user)&.slice(:boost_days, :link)
      end

      # Same test as the Slack message (Message): only while the order is still shipped (or already handed over). A link to the
      # order page and the item name; the tracking number is never emailed.
      def order_shipped(row, user)
        Message.values_for(row, user)&.slice(:item, :link)
      end

      def ship_approved(row, user)
        ship = user.ships.find_by(id: row.subject_id, status: "approved")
        return nil unless ship

        # Flag `earning_boosts` off: one total and no lines, exactly as before.
        boosts = Features.enabled?(:earning_boosts)
        breakdown = ship.coin_lines(with_held: true) if boosts
        # Coins that wait for the boss (Coins::Hold) are not in the ledger yet: the email says which boss they wait for.
        { project: Message.short(ship.project.display_name), hours: Message.hours_text(ship.approved_seconds), boss: (Message.short(ship.held_boss.name) if ship.held_coins.positive?),
          coins: (boosts ? breakdown[:earned] : ship.coin_breakdown(with_held: true)[:total]), lines: (Message.breakdown_lines(breakdown) if boosts),
          crew_pending: (boosts && Message.crew_bonus_pending?(ship, user)), unlock_note: Message.unlock_text(user), verify_url: ShopHelper::VERIFY_URL,
          reduction: Message.reduction_text(ship, reason: punctuated(ship.approved_hours_reason)).strip.presence, payout_note: ship.payout_note.presence, link: Links.ship(ship) }
      end

      # The reviewer's words whole (an email never cuts them), ending in a full stop.
      def punctuated(text) = text.to_s.squish.then { |line| line.match?(/[.!?]\z/) ? line : "#{line}." }

      def ship_rejected(row, user)
        ship = user.ships.find_by(id: row.subject_id, status: "rejected")
        return nil unless ship

        { project: Message.short(ship.project.display_name), reason: Message.sentence(ship.rejection_reason), link: Links.ship(ship) }
      end

      def ship_changes_needed(row, user)
        ship = user.ships.find_by(id: row.subject_id, status: "changes_needed")
        return nil unless ship

        notes = Ships::ReviewerNotes.for(ship)
        { project: Message.short(ship.project.display_name), todos: notes.todos.map { |todo| todo.to_s.squish }, quote: (Message.sentence(notes.quote) if notes.quote),
          link: Links.fix_ship(ship) }
      end
    end
  end
end
