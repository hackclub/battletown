module ShipEvents
  # Where one person stands in the current ship event. Computed from their ships when it is read: one query for the person's ships in the window plus
  # whether they claimed or were granted, and one for the event itself (ShipEvent.current). Nothing is stored, no job runs.
  #
  #   progress = ShipEvents::Progress.for(user)   # nil, or a Progress
  #   progress.state            # :open, :in_review, :earned or :claimed
  #   progress.shipped_seconds  # waiting ships' coded seconds + approved ships' approved seconds (the bar caps it at the goal)
  #   progress.approved_seconds
  #   progress.require_earned!  # raises ShipEvents::NotEarned (a Shop::Error with a message to show) unless :earned
  #
  # THE RULES
  # - What counts: the person's ships SUBMITTED inside [starts_at, ends_at) (`ships.submitted_at`; the start counts, the end does not), whose status is
  #   `submitted` (counts its coded seconds, "waiting") or `approved` (counts its approved seconds). Drafts, rejected, changes-needed and withdrawn ships count
  #   nothing. Approval after the event ended still counts: only the submit time is windowed.
  # - :open       the goal is not reached even counting waiting ships.
  # - :in_review  waiting + approved seconds reach the goal, approved alone does not.
  # - :earned     approved seconds reach the goal, or staff granted the sticker (ShipEventGrant). It can be claimed (ShipEvents::Claim).
  # - :claimed    an `event_sticker` order exists for this event (Order, idempotency key ShipEvent#order_key).
  # - Hours come only from ships, and a ship only counts hours of Hackatime projects linked to a Battletown project, so no other source of hours is added.
  #
  # WHEN `for` GIVES NOTHING (nil): the `ship_event` flag is off for the person, there is no event or it has not started, the event ended and the person
  # is not :in_review, :earned or :claimed (an :open person has nothing left to do), or :claimed is older than CLAIMED_VISIBLE_DAYS (the dashboard stops
  # talking about a sticker they have had for days; the order stays in their orders).
  class Progress
    CLAIMED_VISIBLE_DAYS = 3

    # Reads in one round trip: the sums, how many ships count, the claim's time and the grant's existence.
    READ_SQL = <<~SQL.squish.freeze
      SELECT
        COALESCE(SUM(s.coded_seconds) FILTER (WHERE s.status = 'submitted'), 0) AS waiting,
        COALESCE(SUM(s.approved_seconds) FILTER (WHERE s.status = 'approved'), 0) AS approved,
        COUNT(s.id) AS ships,
        (SELECT o.created_at FROM orders o WHERE o.user_id = :user_id AND o.kind = 'event_sticker' AND o.idempotency_key = :order_key LIMIT 1) AS claimed_at,
        EXISTS (SELECT 1 FROM ship_event_grants g WHERE g.user_id = :user_id AND g.ship_event_id = :event_id) AS granted
      FROM ships s
      WHERE s.user_id = :user_id AND s.status IN ('submitted', 'approved') AND s.submitted_at >= :starts_at AND s.submitted_at < :ends_at
    SQL

    # nil unless the person has something to see (see the rules above). `event:` is for a caller that already holds the event.
    def self.for(user, now: Time.current, event: nil)
      return unless user && Features.enabled?(:ship_event, user)

      event ||= ShipEvent.current(now: now)
      return unless event && !event.upcoming?(now)

      progress = new(user, event, now: now)
      progress.visible? ? progress : nil
    end

    attr_reader :user, :event, :now, :waiting_seconds, :approved_seconds, :ships_count, :claimed_at

    def initialize(user, event, now: Time.current)
      @user = user
      @event = event
      @now = now
      read
    end

    delegate :goal_seconds, :ends_at, to: :event

    def prize = event.prize

    # :claimed, :earned, :in_review or :open.
    def state = self.class.state_for(waiting: waiting_seconds, approved: approved_seconds, goal: goal_seconds, granted: granted?, claimed: !claimed_at.nil?)

    # The one rule, also used for the staff page's counts (ShipEvents::Standings), so the two can never disagree.
    def self.state_for(waiting:, approved:, goal:, granted:, claimed:)
      return :claimed if claimed
      return :earned if granted || approved >= goal
      return :in_review if waiting + approved >= goal

      :open
    end

    def shipped_seconds = waiting_seconds + approved_seconds

    def granted? = @granted

    def claimed? = state == :claimed

    def earned? = state == :earned

    # Whether `for` shows it (see the rules above).
    def visible?
      return claimed_at > now - CLAIMED_VISIBLE_DAYS.days if claimed_at
      return true unless event.ended?(now)

      %i[in_review earned].include?(state)
    end

    # "4 days left", "6 hours left", "Less than an hour left"; nil once the event has ended.
    def time_left_words
      left = ends_at - now
      return if left <= 0

      if left >= 1.day then pluralize_left(left / 1.day, "day")
      elsif left >= 1.hour then pluralize_left(left / 1.hour, "hour")
      else "Less than an hour left"
      end
    end

    # "2h 30m of 5h": the shipped hours capped at the goal, beside a bar.
    def progress_text = "#{short(capped_seconds)} of #{short(goal_seconds)}"

    # The same for a screen reader: "2 hours 30 minutes of 5 hours".
    def progress_words = "#{long(capped_seconds)} of #{long(goal_seconds)}"

    # The goal as words, "5 hours".
    def goal_words = long(goal_seconds)

    # "2h 30m shipped out of 5h": the word "shipped" is there on purpose. Coded hours count for nothing until they are shipped.
    def shipped_text = "#{short(capped_seconds)} shipped out of #{short(goal_seconds)}"

    # The same for a screen reader: "2 hours 30 minutes shipped out of 5 hours".
    def shipped_words = "#{long(capped_seconds)} shipped out of #{long(goal_seconds)}"

    # The last day that counts, as staff and players read it in Eastern time: "Thu, Dec 24". An end at midnight (the usual way to end on a day) is the
    # day before it, because the end itself does not count.
    def ends_on_words = (ends_at - 1.second).in_time_zone(AdminClock.zone).strftime("%a, %b %-d")

    # --- The dashboard's words, so no view assembles any copy ---

    # The line's title: just the sticker, with its news when there is some.
    def line_title
      case state
      when :earned then "Your #{ShipEvents::STICKER_SHORT} is ready"
      when :claimed then "Sticker claimed"
      else ShipEvents::STICKER_SHORT.capitalize
      end
    end

    # The line under it: what is shipped and what is left, or what to do next.
    def line_sub
      case state
      when :claimed then "It is on its way"
      when :earned then "Tap to claim it"
      when :in_review then dotted("#{short(capped_seconds)} shipped, waiting for review", time_left_words)
      else dotted(shipped_text, time_left_words)
      end
    end

    # What a screen reader says for the whole line.
    def line_words
      case state
      when :claimed then "Sticker claimed. It is on its way. See your orders."
      when :earned then "#{ShipEvents::STICKER_SHORT.capitalize} ready to claim. Open details."
      when :in_review then "#{ShipEvents::STICKER_SHORT.capitalize}: #{long(capped_seconds)} shipped, waiting for review#{left_words_tail}. Open details."
      else "#{ShipEvents::STICKER_SHORT.capitalize}: #{shipped_words}#{left_words_tail}. Open details."
      end
    end

    # The pop-up's first sentence: what to do, what you get and by when. Earned and in review say where the player stands.
    def popup_lead
      case state
      when :earned then "Your #{goal_words} are approved. Your #{ShipEvents::STICKER_LONG} is ready to claim."
      when :in_review then "You shipped #{goal_words}. Once a reviewer approves them, we send you a #{ShipEvents::STICKER_LONG}."
      else "Ship #{goal_words} by #{ends_on_words} and we send you a #{ShipEvents::STICKER_LONG}."
      end
    end

    POPUP_SECRET = "Its design is a secret for now.".freeze

    # The pop-up's one sentence of rules, under the bar (open and in review only).
    def popup_rule
      return "Only hours you ship before the end count, and a reviewer has to approve them." unless state == :in_review

      tail = "The sticker is yours once all #{goal_words} are approved."
      approved_seconds.zero? ? "None of your hours are approved yet. #{tail}" : "#{short(approved_seconds)} approved so far. #{tail}"
    end

    # A small hash for the dashboard's live poll, like Shop::StickerUnlock#live_payload: the words as the line shows them, so the page only sets text.
    def live_payload
      { state: state.to_s, key: event.key, name: event.name, shipped: shipped_seconds, approved: approved_seconds, goal: goal_seconds, text: progress_text,
        label: progress_words, time_left: time_left_words, title: line_title, sub: line_sub, words: line_words, shipped_text: shipped_text }
    end

    # Raises ShipEvents::NotEarned (or AlreadyClaimed) with a message that can be shown as it is, unless the sticker is earned and unclaimed.
    def require_earned!
      case state
      when :earned then nil
      when :claimed then raise AlreadyClaimed
      when :in_review then raise NotEarned, "Your shipped hours are waiting for review. The sticker is yours once they are approved."
      else raise NotEarned, open_message
      end
    end

    private

    def read
      sql = ActiveRecord::Base.sanitize_sql_array([ READ_SQL, { user_id: user.id, order_key: event.order_key, event_id: event.id, starts_at: event.starts_at, ends_at: event.ends_at } ])
      waiting, approved, ships, claimed_at, granted = ActiveRecord::Base.connection.select_rows(sql).first
      @waiting_seconds = waiting.to_i
      @approved_seconds = approved.to_i
      @ships_count = ships.to_i
      @claimed_at = claimed_at && ActiveRecord::Type::DateTime.new.cast(claimed_at)&.in_time_zone
      @granted = granted == true || granted == "t"
    end

    def open_message
      left = [ goal_seconds - shipped_seconds, 0 ].max
      done = event.ended?(now) ? " The event is over." : ""
      "Ship #{goal_words} to earn this sticker. #{long(left)} to go.#{done}"
    end

    def capped_seconds = [ shipped_seconds, goal_seconds ].min

    # Pieces of one line joined with a middle dot, leaving out an empty one.
    def dotted(*parts) = parts.compact.join(" · ")

    # ", 4 days left" for a sentence, nothing once the event is over.
    def left_words_tail = time_left_words ? ", #{time_left_words}" : ""

    def pluralize_left(amount, unit)
      count = amount.floor
      "#{count} #{unit.pluralize(count)} left"
    end

    # "2h 30m", "5h", "45m", "0m".
    def short(seconds)
      hours, minutes = (seconds / 60).divmod(60)
      parts = []
      parts << "#{hours}h" if hours.positive?
      parts << "#{minutes}m" if minutes.positive? || parts.empty?
      parts.join(" ")
    end

    # "2 hours 30 minutes", "5 hours", "1 hour", "45 minutes", "0 minutes".
    def long(seconds)
      hours, minutes = (seconds / 60).divmod(60)
      parts = []
      parts << "#{hours} #{'hour'.pluralize(hours)}" if hours.positive?
      parts << "#{minutes} #{'minute'.pluralize(minutes)}" if minutes.positive? || parts.empty?
      parts.join(" ")
    end
  end
end
