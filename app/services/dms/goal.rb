module Dms
  # The {goal} variable for DM copy: the prize the player is working toward, as "your *Raspberry Pi 5*" (name bold in Slack), or "your prize" when they have not
  # picked one, so a message that uses {goal} always renders. Use it from any trigger that wants the prize in its copy.
  module Goal
    FALLBACK = "your prize".freeze

    module_function

    def phrase(user)
      prize = user.prize_key.present? ? Prize.find(user.prize_key) : nil
      prize ? "your *#{prize.name}*" : FALLBACK
    end
  end
end
