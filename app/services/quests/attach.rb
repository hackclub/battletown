module Quests
  # Which quests a player's ship carries. Called by Ships::Submit inside the same transaction that saves the ship (a draft or a submission),
  # with the quest ids the form sent: the ship's attachments become exactly those ids, subject to the rules.
  #
  # - Only quests that are attachable for the player now: live on their local date or within `attach_window_days` before it. A quest that has
  #   expired (or not gone live yet) is never attached; one already attached to this ship stays until the player unticks it, so editing a draft
  #   late does not drop it.
  # - A quest the player set active (and not yet on a submitted ship) is also attachable past the window: it is held for them, with no time limit.
  #   So is a quest of the ship being fixed or taken back (`carried`): it comes along into the new ship.
  # - A quest the player already had CONFIRMED is skipped silently: it counts once per person, so attaching it again does nothing.
  # - At most `max_per_ship` (3) are kept; the rest are dropped.
  # - `notes` ({ quest id => text }, optional) is what the player said they did for each quest; it is saved on the row (an unconfirmed one only).
  # - A confirmed attachment is never changed, and nothing changes once the ship has been decided.
  # - Does nothing while the Flipper flag `quests` is off for the player. `quest_ids: nil` means the form sent nothing about quests: no change.
  module Attach
    module_function

    # Returns the ship's quest ids after the change.
    def call(ship:, quest_ids:, notes: nil, carried: [], now: Time.current, config: Config.current)
      return [] if quest_ids.nil? || !Features.enabled?(:quests, ship.user)
      return ship.ship_quests.pluck(:quest_id) unless ship.status_draft? || ship.status_submitted?

      wanted = Array(quest_ids).map { |id| Integer(id, exception: false) }.compact.uniq
      today = Hours::Days.today(ship.user, now: now)
      confirmed = ShipQuest.confirmed.where(user_id: ship.user_id).pluck(:quest_id)
      held = ship.ship_quests.pluck(:quest_id)
      open = Quest.attachable_on(today, window: config.attach_window_days).where(id: wanted).pluck(:id)
      # A quest the player set active stays attachable past its window (held) until it is on a ship or they turn it off.
      open_by_window = open.dup
      open |= Quests::Board.for(ship.user, now: now, config: config).active_ids & wanted
      # The quests of the ship being fixed or taken back go with it, past the window, like a selected one.
      open |= Array(carried) & wanted
      keep = wanted.select { |id| (open.include?(id) || held.include?(id)) && confirmed.exclude?(id) }.first(config.max_per_ship)

      ship.ship_quests.unconfirmed.where.not(quest_id: keep).destroy_all
      (keep - ship.ship_quests.pluck(:quest_id)).each { |id| ship.ship_quests.create!(user_id: ship.user_id, quest_id: id) }
      save_notes(ship, keep, notes) unless notes.nil?
      # The quests set active on the dashboard are used up by the ship that carries them (the ship's own rows are what a reviewer confirms).
      # A held quest on a draft stays held: a draft that is later unticked or thrown away must not lose it. Only a submitted ship uses it up.
      used = ship.status_submitted? ? keep : keep.select { |id| open_by_window.include?(id) }
      ActiveQuest.where(user_id: ship.user_id, quest_id: used).delete_all
      keep
    end

    def save_notes(ship, ids, notes)
      ship.ship_quests.unconfirmed.where(quest_id: ids).find_each do |row|
        row.update!(note: notes[row.quest_id.to_s].to_s.squish.first(ShipQuest::NOTE_MAX).presence)
      end
    end
  end
end
