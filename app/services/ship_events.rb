# The ship event's errors: friendly Shop::Error subclasses, so the claim controller rescues them with every other shop refusal.
module ShipEvents
  # The dashboard opens the event's pop-up by itself, once per browser session, while a player has shipped nothing yet (data-modal-remember-value keyed by
  # the event). Set to false for a tap-only event: the line is still there, the pop-up opens only when it is tapped.
  ANNOUNCE_POPUP = true

  # The name on the white tag over the pop-up and the claim page. Written here, not taken from the prize, because staff can rename the prize and the
  # tag has room for a short name only.
  STICKER_TAG = "Limited-edition sticker".freeze

  # The one name of the sticker, in two lengths. Short: the dashboard line, its news and the claim page heading. Long (hyphen): sentences, and the prize's and
  # the order's name (PRIZE_NAME starts a title, so it is capitalized). The migration and the seeds write PRIZE_NAME out; test/services/ship_events/names_test.rb keeps them equal.
  STICKER_SHORT = "limited sticker".freeze
  STICKER_LONG = "limited-edition Battletown sticker".freeze
  PRIZE_NAME = "Limited-edition Battletown sticker".freeze
  PRIZE_DESCRIPTION = "A limited edition sticker, earned during a Battletown event. One per person.".freeze

  # Not earned yet. The message says where the person stands.
  class NotEarned < Shop::Error; end

  class AlreadyClaimed < Shop::AlreadyClaimed
    def initialize(msg = "You've already claimed this sticker.") = super
  end
end
