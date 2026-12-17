# The ship event's errors: friendly Shop::Error subclasses, so the claim controller rescues them with every other shop refusal.
module ShipEvents
  # The dashboard opens the event's pop-up by itself, once per browser session, while a player has shipped nothing yet (data-modal-remember-value keyed by
  # the event). Set to false for a tap-only event: the line is still there, the pop-up opens only when it is tapped.
  ANNOUNCE_POPUP = true

  # The name on the white tag over the pop-up and the claim page. Written here, not taken from the prize, because staff can rename the prize and the
  # tag has room for a short name only.
  STICKER_TAG = "Limited-edition sticker".freeze

  # Not earned yet. The message says where the person stands.
  class NotEarned < Shop::Error; end

  class AlreadyClaimed < Shop::AlreadyClaimed
    def initialize(msg = "You've already claimed this sticker.") = super
  end
end
