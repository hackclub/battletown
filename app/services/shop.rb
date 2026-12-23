module Shop
  # Every shop failure is one of these, with a message that is fine to show to the person (no ids, no internals).
  class Error < StandardError; end

  class NotVerified < Error
    def initialize(msg = "Coins unlock when you verify your identity with Hack Club.") = super
  end

  # Verified but not eligible for Hack Club YSWS programs (flag `eligibility_gate`). Kind, and never says why.
  class NotEligible < Error
    TEXT = "Prizes are only available to people who qualify for Hack Club YSWS programs. Your account does not qualify yet.".freeze

    def initialize(msg = "#{TEXT} #{Eligibility::Config.current.help_line}") = super
  end

  # Verified, but the sign-in copy of the verification is older than the maximum age (flag `eligibility_gate`).
  class NeedsRecheck < Error
    TEXT = "Sign in again to refresh your verification.".freeze

    def initialize(msg = TEXT) = super
  end

  class InsufficientCoins < Error
    def initialize(msg = "You don't have enough coins for that yet.") = super
  end

  class UnknownPrize < Error
    def initialize(msg = "That item isn't in the armoury.") = super
  end

  # The item exists but staff have archived it: it can no longer be bought (people who already ordered it keep their order).
  class ItemUnavailable < Error
    def initialize(msg = "That item isn't in the armoury any more.") = super
  end

  class FreeItem < Error
    def initialize(msg = "That one is free: claim it from the armoury instead of buying it.") = super
  end

  # The free sticker before the player has coded enough (Shop::StickerUnlock). The message says how long is left.
  class StickerLocked < Error; end

  # A staff member with simulated time on their own account (StaffSimulation): the free sticker is a real order, so it waits for the reset.
  class SimulatedTime < Error
    def initialize(msg = "Remove simulated time first: the free sticker is a real order, and simulated staff time doesn't count for it.") = super
  end

  class AlreadyClaimed < Error
    def initialize(msg = "You've already claimed your free sticker.") = super
  end

  # The same idempotency key was reused for a different request.
  class PriceChanged < Error
    def initialize(msg = "The price changed while you were looking. Check the new price and place the order again.") = super
  end

  class KeyConflict < Error
    def initialize(msg = "That request was already used for something else. Please try again.") = super
  end

  # Choices on an item (colour, size: plans/shop-options.md). Every one is refused with a message that can be shown as it is: the labels in
  # them are staff-written and are escaped by the page. A refusal never writes anything, and nothing a person sent is silently dropped.
  class OptionsError < Error; end

  # `options` was not a flat Hash of short keys to short keys (an array, a nested hash, a number, too many entries).
  class OptionsMalformed < OptionsError
    def initialize(msg = "Those choices weren't in a form we could read. Please choose again.") = super
  end

  # A group that is not offered for this item (unknown, archived, or with nothing left to choose).
  class OptionGroupUnknown < OptionsError
    def initialize(msg = "One of the choices isn't offered for this item any more. Please choose again.") = super
  end

  class OptionUnknown < OptionsError
    def initialize(msg = "That choice isn't offered for this item. Please choose again.") = super
  end

  # The option exists but staff have archived it.
  class OptionUnavailable < OptionsError
    def initialize(label = nil)
      super(label.present? ? "#{label} isn't available any more. Please choose again." : "That choice isn't available any more. Please choose again.")
    end
  end

  class OptionRequired < OptionsError
    def initialize(label = nil) = super(label.present? ? "Choose #{label}." : "Make all the choices that are asked for.")
  end

  # Someone else changed the choices on this order first (or the catalogue moved under the request).
  class OptionsChanged < OptionsError
    def initialize(msg = "The choices on this order changed while you were looking. Check them and try again.") = super
  end
end
