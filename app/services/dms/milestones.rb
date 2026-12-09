module Dms
  # The milestone DMs, ported from Save Point (its first-session and halfway DMs). An after-sync step; each milestone is its own message (its own copy and its
  # own switch and stats) and goes to a player once (subject "milestone:<name>", and max_sends_per_user 1):
  #
  #   milestone_first_session  the player's first counted day ever (CountedDay.first_ever?: no earlier day in daily_results counted, so a veteran never gets it)
  #   milestone_halfway        the coin balance reached half the price of the prize they picked and is not yet the whole price (the dashboard's prize bar).
  #                            Coins only arrive when a ship is approved, so this fires on the first sync after the approval that crossed halfway.
  #
  # Like Save Point, reaching a later milestone first means the earlier one is never sent: first_session is not offered once halfway was reached or sent.
  # The two take part in the engine's global caps. Their goal is the click (Dms::Conversions).
  # "Enough to ship your first version" is not ported: Battletown has no minimum to ship, and the ship reminder DM (Dms::CommitShipReminder) already says it.
  module Milestones
    FIRST_SESSION = "milestone_first_session".freeze
    HALFWAY = "milestone_halfway".freeze

    module_function

    # The DmSend (or nil, as Engine.offer does). At most one milestone per call.
    def call(user, now: Time.current)
      return nil unless user&.onboarded?

      halfway(user, now) || first_session(user, now)
    end

    # True when the first-session milestone is on and today is this player's first counted day: it speaks, and the cheer stays quiet.
    def speaks_instead?(user, today)
      DmMessage.exists?(key: FIRST_SESSION, enabled: true) && CountedDay.first_ever?(user, today)
    end

    def halfway(user, now)
      _message, reason = Engine.check(user: user, key: HALFWAY, subject_key: "milestone:halfway", now: now)
      return nil if reason
      return nil unless halfway_reached?(user)

      prize = Progress.paid_prize(user)
      balance = Progress.balance(user)
      vars = { coins: Progress.coins_text(balance), price: Progress.coins_text(prize.coins), coins_of_price: Progress.coins_of_text(balance, prize.coins), prize: prize.name }
      Engine.offer(user: user, key: HALFWAY, subject_key: "milestone:halfway", vars: vars, buttons_vars: { dashboard_url: Notifications::Links.dashboard }, now: now)
    end
    private_class_method :halfway

    def first_session(user, now)
      today = Hours::Days.today(user.time_zone, now: now)
      _message, reason = Engine.check(user: user, key: FIRST_SESSION, subject_key: "milestone:first_session", now: now)
      return nil if reason
      return nil if halfway_reached?(user) || DmSend.where(user_id: user.id, dm_message_id: DmMessage.where(key: HALFWAY).select(:id)).exists?
      return nil unless CountedDay.first_ever?(user, today)

      minutes = Hours::Totals.seconds_for_date(user, today) / 60
      vars = { minutes: minutes, minutes_text: Words.count(minutes, "minute"), prize_tail: Progress.prize_tail(user) }
      Engine.offer(user: user, key: FIRST_SESSION, subject_key: "milestone:first_session", vars: vars,
                   buttons_vars: { dashboard_url: Notifications::Links.dashboard }, now: now)
    end
    private_class_method :first_session

    # Half the price or more, less than all of it, of a paid prize.
    def halfway_reached?(user)
      prize = Progress.paid_prize(user)
      return false unless prize

      balance = Progress.balance(user)
      balance * 2 >= prize.coins && balance < prize.coins
    end
    private_class_method :halfway_reached?
  end
end
