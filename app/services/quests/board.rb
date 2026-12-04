module Quests
  # What one player sees of the quests: today's quests (their local date) and the ones they may still attach, each with where it stands
  # for THEM. Never another person's progress. Read by the dashboard and the ship form; nothing is stored.
  #
  # A quest's state for a player is :confirmed (a reviewer already counted it, so it can't pay again), :attached (on a ship of theirs that is a
  # draft or waiting for review), :active (set active on the dashboard, to be preselected on their next ship) or :open. An expired quest is never offered, except one already attached to the ship being edited.
  class Board
    Item = Data.define(:quest, :state, :ship_id) do
      def confirmed? = state == :confirmed
      def attached? = state == :attached
      def active? = state == :active
      def open? = state == :open
    end

    attr_reader :today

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
    def choices_for(ship = nil)
      quests = Quest.attachable_on(today, window: @config.attach_window_days).without_content.to_a.sort_by { |quest| [ -quest.starts_on.jd, @config.tiers.index(quest.difficulty) || @config.tiers.size, quest.id ] }
      held = ship&.persisted? ? Quest.daily.without_content.where(id: ship.ship_quests.select(:quest_id)).to_a : []
      items_for((quests + held).uniq(&:id)).reject { |item| item.confirmed? }
    end

    # The player's active quests that can still be attached (live today or inside the window, not counted before), in the order they were set.
    def active_ids
      ActiveQuest.where(user_id: @user.id, quest_id: Quest.attachable_on(today, window: @config.attach_window_days).select(:id))
                 .where.not(quest_id: ShipQuest.confirmed.where(user_id: @user.id).select(:quest_id)).order(:created_at, :id).pluck(:quest_id)
    end

    def item_for(quest) = items_for([ quest ]).first

    # Sets a quest active. Returns nil when it worked (or already was), else the reason in words.
    def activate(quest)
      return "That quest isn't open any more." unless Quest.attachable_on(today, window: @config.attach_window_days).exists?(id: quest.id)
      return "A reviewer already counted that quest for you." if ShipQuest.confirmed.exists?(user_id: @user.id, quest_id: quest.id)

      ActiveRecord::Base.transaction do
        @user.lock!
        ids = active_ids
        return nil if ids.include?(quest.id)
        return "You can have #{@config.max_per_ship} active quests at once. Turn one off first." if ids.size >= @config.max_per_ship

        ActiveQuest.create!(user_id: @user.id, quest_id: quest.id, created_at: Time.current)
      end
      @active_ids = nil
      nil
    end

    # Quest ids attached to this ship now.
    def attached_ids(ship) = ship&.persisted? ? ship.ship_quests.pluck(:quest_id) : []

    # The percent the best of the player's open ships would earn if the reviewer confirmed every quest on it (the biggest `max_per_ship`
    # of them, each at its difficulty's percent): for the "you're earning" line.
    def pending_percent
      rows = ShipQuest.unconfirmed.joins(:ship, :quest).where(user_id: @user.id, ships: { status: %w[draft submitted] }).pluck(:ship_id, "quests.difficulty")
      rows.group_by(&:first).values.map { |ship_rows| ship_rows.map { |(_, difficulty)| @config.percent(difficulty) }.sort.reverse.first(@config.max_per_ship).sum }.max.to_i
    end

    private

    def items_for(quests)
      confirmed = ShipQuest.confirmed.where(user_id: @user.id, quest_id: quests.map(&:id)).pluck(:quest_id)
      attached = open_attachments
      active = active_ids
      quests.map do |quest|
        state = if confirmed.include?(quest.id) then :confirmed elsif attached.key?(quest.id) then :attached elsif active.include?(quest.id) then :active else :open end
        Item.new(quest: quest, state: state, ship_id: attached[quest.id]&.first)
      end
    end

    # { quest id => [ship ids] } for the quests on the player's draft or waiting ships that no reviewer has confirmed.
    def open_attachments
      @open_attachments ||= ShipQuest.unconfirmed.joins(:ship).where(user_id: @user.id, ships: { status: %w[draft submitted] }).pluck(:quest_id, :ship_id)
                                     .group_by(&:first).transform_values { |rows| rows.map(&:last) }
    end
  end
end
