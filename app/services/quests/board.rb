module Quests
  # What one player sees of the quests: today's quests (their local date) and the ones they may still attach, each with where it stands
  # for THEM. Never another person's progress. Read by the dashboard and the ship form; nothing is stored.
  #
  # A quest's state for a player is :confirmed (a reviewer already counted it, so it can't pay again), :attached (on a ship of theirs that is a
  # draft or waiting for review), :active (set active on the dashboard, to be preselected on their next ship) or :open. An expired quest is never offered,
  # except one already attached to the ship being edited and one the player set active: that one is HELD (frozen) past its window, with no time
  # limit, until a ship carries it (the reviewer then decides) or they turn it off.
  class Board
    Item = Data.define(:quest, :state, :ship_id, :held, :replaces) do
      # Held: selected by the player and past its attach window, so kept for them until they ship it or unselect it.
      def held? = held == true
      # For an open quest: the HELD active quest of the same difficulty that selecting this one would drop (nil when there is none, or when the one it
      # would drop is from today and can be picked again), so the row can warn first.
      def replaces_held? = replaces.present?
      def confirmed? = state == :confirmed
      def attached? = state == :attached
      def active? = state == :active
      def open? = state == :open
    end

    attr_reader :today, :replaced

    def self.for(user, now: Time.current, config: Config.current) = new(user, now: now, config: config)

    def initialize(user, now:, config:)
      @user = user
      @config = config
      @today = Hours::Days.today(user, now: now)
    end

    # The quests that went live today, at most `per_day`.
    def today_items = items_for(Quest.tier_order(Quest.daily.without_content.where(starts_on: today).chronological.limit(@config.per_day).to_a, config: @config))

    # What the ship form offers: today's quests and those within the attach window, newest first, plus any already on `ship` (so an
    # expired attachment of the draft stays visible and can be unticked). A quest already confirmed is left out: it counts once.
    def choices_for(ship = nil, carried: [])
      quests = Quest.attachable_on(today, window: @config.attach_window_days).without_content.to_a.sort_by { |quest| [ -quest.starts_on.jd, @config.tiers.index(quest.difficulty) || @config.tiers.size, quest.id ] }
      held = ship&.persisted? ? Quest.daily.without_content.where(id: ship.ship_quests.select(:quest_id)).to_a : []
      carried = Quest.daily.without_content.where(id: carried).to_a
      items_for((quests + held_quests + held + carried).uniq(&:id)).reject { |item| item.confirmed? }
    end

    # What the ship form ticks before the player touches it. A new ship: the carried quests (Quests::Carry), then the active ones. A draft: what it
    # holds, plus any carried quest there is room for (one per difficulty).
    def preticked(ship, carried:)
      return (carried | active_ids).first(@config.max_per_ship) unless ship.persisted?

      attached = attached_ids(ship)
      tiers = Quest.where(id: attached | carried).pluck(:id, :difficulty).to_h
      extra = (carried - attached).uniq { |id| tiers[id] }.reject { |id| tiers.values_at(*attached).include?(tiers[id]) }
      (attached + extra).first([ @config.max_per_ship, attached.size ].max)
    end

    # The player's active quests that can still be attached (live today or inside the window, or held past it; not counted before), in the order
    # they were set. A held quest keeps its slot under the `max_per_ship` cap.
    def active_ids
      @active_ids ||= ActiveQuest.where(user_id: @user.id, quest_id: Quest.daily.where(starts_on: ..today).select(:id))
                 .where.not(quest_id: ShipQuest.confirmed.where(user_id: @user.id).select(:quest_id)).order(:created_at, :id).pluck(:quest_id)
    end

    # The quests the player set active whose window has closed, oldest first (each is HELD for them, see above).
    def held_quests
      Quest.daily.without_content.where(id: active_ids).where(starts_on: ...(today - @config.attach_window_days)).chronological.to_a
    end

    # The same as dashboard rows, for the dashboard to show under today's quests.
    def held_items = items_for(held_quests)

    def item_for(quest) = items_for([ quest ]).first

    # Sets a quest active. A player has at most ONE active quest per difficulty: selecting one of a difficulty they already hold REPLACES the
    # current one (`replaced` is then that quest). Returns nil when it worked (or already was), else the reason in words.
    def activate(quest)
      @replaced = nil
      return "That quest isn't open any more." unless Quest.attachable_on(today, window: @config.attach_window_days).exists?(id: quest.id)
      return "A reviewer already counted that quest for you." if ShipQuest.confirmed.exists?(user_id: @user.id, quest_id: quest.id)

      ActiveRecord::Base.transaction do
        @user.lock!
        @active_ids = nil # what is active now that the row is locked, not what an earlier read saw
        ids = active_ids
        return nil if ids.include?(quest.id)
        # Older rows could hold several of one difficulty (before the one-per-difficulty rule): all of them are dropped, so the new row is valid.
        sames = Quest.where(id: ids, difficulty: quest.difficulty).chronological.to_a
        same = sames.first
        return "You can have #{@config.max_per_ship} active quests at once. Turn one off first." if same.nil? && ids.size >= @config.max_per_ship

        if same
          ActiveQuest.where(user_id: @user.id, quest_id: sames.map(&:id)).delete_all
          @replaced = same
        end
        ActiveQuest.create!(user_id: @user.id, quest_id: quest.id, created_at: Time.current)
      end
      @active_ids = nil
      nil
    end

    # Quest ids attached to this ship now.
    def attached_ids(ship) = ship&.persisted? ? ship.ship_quests.pluck(:quest_id) : []

    # The percent the best of the player's open ships would earn if the reviewer confirmed every quest on it (one per difficulty, the biggest
    # `max_per_ship` of them, each at its difficulty's percent, as Quests::Bonus pays): for the "you're earning" line.
    def pending_percent
      rows = ShipQuest.unconfirmed.joins(:ship, :quest).where(user_id: @user.id, ships: { status: %w[draft submitted] }).pluck(:ship_id, "quests.difficulty")
      rows.group_by(&:first).values.map { |ship_rows| Bonus.counted_tiers(ship_rows.map(&:last), @config).sum { |tier| @config.percent(tier) } }.max.to_i
    end

    private

    def items_for(quests)
      confirmed = ShipQuest.confirmed.where(user_id: @user.id, quest_id: quests.map(&:id)).pluck(:quest_id)
      attached = open_attachments
      active = active_ids
      held_by_tier = Quest.where(id: active, difficulty: quests.map(&:difficulty).uniq).where(starts_on: ...(today - @config.attach_window_days)).index_by(&:difficulty)
      quests.map do |quest|
        state = if confirmed.include?(quest.id) then :confirmed elsif attached.key?(quest.id) then :attached elsif active.include?(quest.id) then :active else :open end
        Item.new(quest: quest, state: state, ship_id: attached[quest.id]&.first, held: state == :active && quest.starts_on < today - @config.attach_window_days,
                  replaces: (state == :open ? held_by_tier[quest.difficulty] : nil))
      end
    end

    # { quest id => [ship ids] } for the quests on the player's draft or waiting ships that no reviewer has confirmed.
    def open_attachments
      @open_attachments ||= ShipQuest.unconfirmed.joins(:ship).where(user_id: @user.id, ships: { status: %w[draft submitted] }).pluck(:quest_id, :ship_id)
                                     .group_by(&:first).transform_values { |rows| rows.map(&:last) }
    end
  end
end
