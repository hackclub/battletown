module Shop
  # The free signup sticker: one per person, no coins, allowed even before identity is verified. Calling it again
  # raises Shop::AlreadyClaimed (a unique index backs this up, so a race cannot make two). With `address_required: true` (a
  # physical sticker) it is claimed together with its shipping address, in one transaction, exactly like Orders::Place
  # (draft key "sticker"). Only once the player has coded enough (Shop::StickerUnlock, config/game.yml stickers.unlock_minutes): before
  # that it raises Shop::StickerLocked and writes nothing.
  class ClaimSticker
    def self.call(...) = new(...).call

    def initialize(user:, address_id: nil, address_required: false)
      @user = user
      @address_id = address_id
      @address_required = address_required
    end

    def call
      prize = Prize.free_signup or raise ItemUnavailable # none on offer: staff archived it
      # Staff with simulated time on the account wait for the reset; someone no longer staff has the leftover rows taken out (StaffSimulation).
      # Before the claim's own transaction, so that removal stays even when the claim is then refused (not unlocked yet), and once more under
      # the row lock, which simulated time is added under too (StaffSimulation::Change), so none can arrive between the check and the order.
      raise SimulatedTime if StaffSimulation.blocks?(@user, trigger: "sticker_claim")
      @user.with_lock do
        raise AlreadyClaimed if Order.exists?(user_id: @user.id, kind: "signup_sticker")
        raise SimulatedTime if StaffSimulation.blocks?(@user, trigger: "sticker_claim")

        StickerUnlock.new(@user).require_unlocked!

        order = Order.create!(user: @user, prize_key: prize.key, prize_name: prize.name, coins: 0, kind: "signup_sticker",
                              idempotency_key: "signup_sticker")
        Orders::AttachAddress.for_new_order!(order: order, user: @user, draft_key: "sticker", address_id: @address_id) if @address_required
        Orders::CostSnapshot.call(order)
        Analytics::Product.order_placed(order)
        order
      end
    rescue ActiveRecord::RecordNotUnique
      raise AlreadyClaimed
    end
  end
end
