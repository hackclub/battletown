module ShipEvents
  # Claims the current ship event's limited sticker: one per person per event, no coins, allowed before identity is verified (like the free signup
  # sticker, Shop::ClaimSticker, which this copies). Only once it is earned (ShipEvents::Progress#require_earned!: shipped hours at the goal, whatever the review said,
  # or a staff grant); before that it raises ShipEvents::NotEarned and writes nothing. Claiming stays open after the event ends, so someone who earned it in time still can.
  # Calling it again raises ShipEvents::AlreadyClaimed (the unique index on orders (user_id, idempotency_key) backs it up, so a race cannot make two).
  # With `address_required: true` (a posted sticker) it is claimed together with its address in one transaction, exactly like Orders::Place
  # (draft key DRAFT_KEY). Always for ShipEvent.current: the event the dashboard shows.
  class Claim
    # The address offer's draft key (letters, numbers, - and _ only: AddressOffer::DRAFT_FORMAT).
    DRAFT_KEY = "event-sticker".freeze

    def self.call(...) = new(...).call

    def initialize(user:, address_id: nil, address_required: false)
      @user = user
      @address_id = address_id
      @address_required = address_required
    end

    def call
      raise Shop::ItemUnavailable unless Features.enabled?(:ship_event, @user)

      event = ShipEvent.current or raise Shop::ItemUnavailable
      prize = event.prize
      raise Shop::ItemUnavailable unless prize&.active? && prize.event?

      raise Shop::SimulatedTime if StaffSimulation.blocks?(@user, trigger: "event_sticker_claim")
      @user.with_lock do
        raise Shop::SimulatedTime if StaffSimulation.blocks?(@user, trigger: "event_sticker_claim")
        raise AlreadyClaimed if Order.exists?(user_id: @user.id, kind: "event_sticker", idempotency_key: event.order_key)

        Progress.new(@user, event).require_earned!

        order = Order.create!(user: @user, prize_key: prize.key, prize_name: prize.name, coins: 0, kind: "event_sticker", idempotency_key: event.order_key)
        Orders::AttachAddress.for_new_order!(order: order, user: @user, draft_key: DRAFT_KEY, address_id: @address_id) if @address_required
        Orders::CostSnapshot.call(order)
        Analytics::Product.order_placed(order)
        order
      end
    rescue ActiveRecord::RecordNotUnique
      raise AlreadyClaimed
    end
  end
end
