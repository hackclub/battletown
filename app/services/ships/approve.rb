module Ships
  # Staff approval of a submitted ship, in ONE transaction under the user's and then the ship's row lock: the status is
  # checked again, the ship becomes approved and Coins::ApproveShip credits the user (base coins plus streak bonus
  # coins). The credit is idempotent by the ship reference, and a second approver (or a double click) finds the ship already
  # approved and does nothing, so one ship never pays twice. If anything fails, the status change and the credit
  # roll back together.
  #
  # `approved_seconds` can only be lowered from what was coded and must be a whole number of config steps (0.25 h)
  # unless it is exactly the coded time. Streak days still inside the settling grace period earn no bonus yet:
  # `unsettled_dates` lists them (before approving, with `.unsettled_dates(ship)`, and afterwards in the Result) and
  # a note is kept on the ship (`payout_note`). Settling happens first, with the real hours source, outside the
  # locks; the payout itself is spread over the ship's own snapshot (Ships::SnapshotSource).
  #
  # `confirmed_quest_ids` are the quests the reviewer ticked on the review page (Quests::Bonus: only quests attached to this ship, their difficulty percent each on the
  # first 5 approved hours, one per difficulty and 3 at most, each once per player).
  #
  # Staff can never approve their own ship (`OwnShip`, a kind of Invalid, so the friendly message reaches the admin).
  #
  # Emits `ship_approved.battletown` (ship_id only) after the transaction commits. The boss is not re-checked: the hours
  # on the ship now count as approved, which can only lower the damage, and a recorded defeat is never cleared.
  module Approve
    class Invalid < ArgumentError; end

    OWN_SHIP_MESSAGE = "You can't review your own ship. Ask another reviewer.".freeze
    class OwnShip < Invalid
      def initialize(message = OWN_SHIP_MESSAGE) = super
    end

    Result = Data.define(:status, :ship, :unsettled_dates, :credit, :quests) do
      def approved? = status == :approved
      def unavailable? = status == :unavailable
    end

    module_function

    # Result#status is :approved (done now) or :unavailable (not waiting for review any more: nothing was changed).
    def call(ship:, reviewer:, approved_seconds:, confirmed_quest_ids: [], technical_features: nil, overrides: {}, reduction_reason: nil, approval_message: nil, next_time_todos: nil, now: Time.current, config: Config.current)
      raise OwnShip if ship.user_id == reviewer&.id

      seconds = validate!(ship, approved_seconds, config)
      reduction = reduction_reason.to_s.squish
      message = clean_message(approval_message)
      next_time = next_time_from(next_time_todos)
      limits = Limits.for(ship)
      raise Invalid, "AI use is over a third of the coded time, so this ship is rejected rather than approved." if limits.over_third?
      raise Invalid, "Say what looked AI-generated, since the AI figure was raised." if limits.ai_raised? && ship.reviewer_ai_reason.to_s.strip.empty?
      lowered = seconds < ship.coded_seconds
      # The AI cut needs no reason (Savepoint); only going below what the limits allow does.
      if lowered && !limits.top?(seconds)
        raise Invalid, "Say why the hours were lowered." if reduction.empty? || reduction == limits.reason.to_s
        raise Invalid, "The reason for lowering the hours can be up to 800 characters." if reduction.length > 800
      end
      # The reason box comes filled with the limits' own sentence (the reviewer may add to or change it), as Savepoint keeps it in deflation_reason.
      stored_reason = ((reduction.presence || limits.reason)&.first(800) if lowered)
      # Whatever the cut, the Unified YSWS justification must say why: the limits' own sentence counts, a bare rounding-sized cut does not.
      raise Invalid, "Say why the hours were lowered." if lowered && stored_reason.blank?
      # The blockers are enforced by the review page (Admin::ShipsController, through ApprovalBlockers.check!); here the reasons that lifted them are only kept.
      blockers = ApprovalBlockers.call(ship)
      Game::Settle.call(ship.user, through: now)

      result = nil
      # Lock order: the user's row, then the ship's. Ships::Submit and Project#discard! hold the user and then write
      # ship rows, so taking the ship first here could deadlock with them (projects/battletown/specs/contract.md, "Row lock order").
      ship.user.with_lock do
        ship.lock!
        next result = Result.new(status: :unavailable, ship: ship, unsettled_dates: [], credit: nil, quests: Quests::Bonus::Result.none) unless ship.status_submitted?

        # The hours may have moved since they were checked above (Ships::DoubleClaimFloor rewrites a waiting ship): check again on the locked row, so more is never paid than is coded.
        validate!(ship, seconds, config)
        raise Invalid, ApprovalBlockers::HELD_MESSAGE if ApprovalBlockers.held_for_cutoff?(ship) # a cutoff may have emptied it since the page was read

        credit = Coins::ApproveShip.call(user: ship.user, ship_reference: ship, approved_seconds: seconds, window_dates: ship.window_dates,
                                         hours_since_previous_ship_before_window: 0, first_ship: ship.first_on_project?, source: SnapshotSource.new(ship), now: now)
        note = payout_note(credit.unsettled_dates)
        ship.update!(status: "approved", approved_seconds: seconds, reviewer: reviewer, reviewed_at: now, payout_note: note,
                     technical_features: technical_features.to_s.squish.presence, approved_hours_reason: stored_reason,
                     approval_overrides: ApprovalBlockers.reasons(blockers, overrides), approval_message: message, next_time_todos: next_time)
        # The reviewer's ticked quests, paid as their own ledger rows in this same transaction (Quests::Bonus). A rejected ship never reaches this.
        quests = Quests::Bonus.call(ship: ship, confirmed_quest_ids: confirmed_quest_ids, now: now)
        result = Result.new(status: :approved, ship: ship, unsettled_dates: credit.unsettled_dates, credit: credit, quests: quests)
      end
      ActiveSupport::Notifications.instrument("ship_approved.battletown", ship_id: ship.id) if result.approved?
      result
    end

    # The ship's window dates whose streak day is not final yet (no bonus for them if approved now), as ApproveShip counts them:
    # a date is final once it has a daily_results row, or once its clock has run out (approving settles it first). The row
    # matters after a move west, when the new zone's clock has not reached a date that already settled.
    def unsettled_dates(ship, now: Time.current)
      zone = Game::Days.zone(ship.user.time_zone)
      first_counted = Hours::Days.first_counted_date(ship.user)
      dates = ship.window_dates
      settled = DailyResult.where(user_id: ship.user_id, local_date: dates).pluck(:local_date).to_set
      dates.reject { |date| date < first_counted || settled.include?(date) || Game::Days.settled?(date, zone, now) }
    end

    # Hours text from the form ("1.25") to whole seconds, or the coded time when blank. Raises Invalid with a friendly message.
    def seconds_from_hours(ship, text)
      return Limits.for(ship).most if text.to_s.strip.empty?

      # A plain decimal only: BigDecimal would happily expand "1e100000000" (tens of seconds of CPU) before any bound is checked.
      raise ArgumentError unless text.to_s.strip.match?(/\A\d{1,6}(?:\.\d{1,6})?\z/)

      hours = BigDecimal(text.to_s.strip)
      seconds = (hours * 3600)
      raise Invalid, "Approved hours must be a number such as 1.5." unless seconds.frac.zero?

      seconds.to_i
    rescue ArgumentError
      raise Invalid, "Approved hours must be a number such as 1.5."
    end

    def validate!(ship, seconds, config)
      raise Invalid, "Approved hours must be a whole number of seconds." unless seconds.is_a?(Integer)
      raise Invalid, "Approve at least one step (#{step_text(config, ship)} hours), or reject the ship." unless seconds.positive?
      raise Invalid, "You can approve up to the #{hours_text(ship.coded_seconds)} hours coded, not more." if seconds > ship.coded_seconds
      limits = Limits.for(ship)
      raise Invalid, "AI coding counts at a third here, so you can approve up to #{hours_text(limits.most)} hours." if seconds > limits.most
      raise Invalid, "Approved hours go in steps of #{step_text(config, ship)} (or all the hours allowed)." unless seconds == ship.coded_seconds || seconds == limits.most || (seconds % config.step_seconds_for(ship.coded_seconds)).zero?

      seconds
    end

    # The reviewer's words to the player: stripped, runs of blank lines squeezed to one, single line breaks kept; nil when there is nothing.
    def clean_message(text)
      message = text.to_s.gsub(/\r\n?/, "\n").gsub(/[\p{Cc}&&[^\n]]/, " ").gsub(/[^\S\n]+/, " ").gsub(/ ?\n ?/, "\n").gsub(/\n{3,}/, "\n\n").strip
      return if message.empty?
      raise Invalid, "The message to the player can be up to #{Ship::APPROVAL_MESSAGE_MAX} characters (this one is #{message.length})." if message.length > Ship::APPROVAL_MESSAGE_MAX

      message
    end

    # The "changes for next time" box: one to-do a line, as the Changes needed list is read (Ships::RequestChanges.todo_from). Empty is fine.
    def next_time_from(text)
      todos = Ships::TodoText.unique(text.to_s.split(/\r\n?|\n/).map { |line| RequestChanges.todo_from(line) }.compact_blank)
      raise Invalid, "Ask for up to #{Ship::TODO_MAX} things for next time (this has #{todos.size})." if todos.size > Ship::TODO_MAX
      raise Invalid, "The list for next time can be up to #{Ship::CHANGES_MAX} characters (this one is #{RequestChanges.reason_from(todos).length})." if RequestChanges.reason_from(todos).length > Ship::CHANGES_MAX

      todos
    end

    def payout_note(dates)
      return if dates.empty?

      "Bonus coins for #{dates.size} recent #{'day'.pluralize(dates.size)} (#{dates.map(&:iso8601).join(', ')}) were not included: those days were not final yet when this was approved.".truncate(Ship::NOTE_MAX)
    end

    def step_text(config, ship) = format("%g", config.step_seconds_for(ship.coded_seconds) / 3600.0)

    def hours_text(seconds) = format("%.2f", seconds / 3600.0).sub(/\.?0+\z/, "")

    private_class_method :validate!, :clean_message, :next_time_from, :payout_note, :step_text, :hours_text
  end
end
