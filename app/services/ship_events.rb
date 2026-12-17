# The ship event's errors: friendly Shop::Error subclasses, so the claim controller rescues them with every other shop refusal.
module ShipEvents
  # Not earned yet. The message says where the person stands.
  class NotEarned < Shop::Error; end

  class AlreadyClaimed < Shop::AlreadyClaimed
    def initialize(msg = "You've already claimed this sticker.") = super
  end
end
