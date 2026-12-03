module StaffSimulation
  # One request from the "Simulate time" panel, on the signed-in staff member's own account. A form object: build it from the request, call
  # `add!`, `fill!` or `reset!`, and read `errors` (friendly sentences) when it raises Invalid. Each runs under your row lock, in one
  # transaction: the ledger rows (AdminUsers::SimulatedHours), the re-settle of your streak days and ONE audit row, or nothing at all.
  #
  # - add!    `minutes` (1 to the daily cap) on `date` (your local date, the last MAX_BACK_DAYS days), counted toward `target`. Clamped so the
  #           day never passes the daily cap; a day already at the cap is refused. The form's one-time `token` makes a repeated submit write once.
  # - fill!   "Fill the last N days" (`days`, 1 to MAX_BACK_DAYS, ending today): tops every date up to the 15-minute streak mark
  #           (streaks.quick_minutes) and leaves a date that already has it alone, so pressing it twice adds nothing the second time.
  # - reset!  Takes every simulated second back out, per date and Hackatime project, removes the made-up link and re-settles. Twice is harmless.
  # An add or a fill is refused while one of your ships waits for review (check_no_waiting_ship); the reset never is.
  class Change
    include ActiveModel::Model
    include ActiveModel::Attributes

    class Invalid < StandardError
      attr_reader :change

      def initialize(change)
        @change = change
        super(change.errors.full_messages.to_sentence)
      end
    end

    # status: :applied (written now), :duplicate (this add's token was already used) or :nothing (nothing left to do: a fill of days that
    # already count, a reset with nothing simulated). `seconds` is what was put on (or, for a reset, taken off); `capped` says an add was cut
    # down to the room left under the daily cap.
    Outcome = Data.define(:status, :seconds, :days, :capped) do
      def applied? = status == :applied
    end

    TOKEN_FORMAT = AdminUsers::Adjustment::TOKEN_FORMAT

    attribute :minutes, :string
    attribute :date, :string
    attribute :target, :string
    attribute :days, :string
    attribute :token, :string

    attr_reader :staff

    def initialize(staff:, **attributes)
      super(**attributes)
      @staff = staff
    end

    def today = @today ||= Hours::Days.today(staff)

    def earliest_date = StaffSimulation.earliest_date(staff, today: today)

    def local_date
      text = date.to_s
      text.match?(/\A\d{4}-\d{2}-\d{2}\z/) ? Date.iso8601(text) : nil
    rescue ArgumentError
      nil
    end

    def whole_minutes = minutes.to_s.match?(/\A\d{1,5}\z/) ? minutes.to_i : nil

    def day_count = days.to_s.match?(/\A\d{1,2}\z/) ? days.to_i : nil

    def add!
      check { check_minutes; check_date; check_target; check_no_waiting_ship }
      locked do
        next Outcome.new(status: :duplicate, seconds: 0, days: 0, capped: false) if HourEntry.exists?(user_id: staff.id, idempotency_key: "staff_sim:#{token}")

        room = (Hours::Config.current.daily_cap_seconds - HourEntry.where(user_id: staff.id, local_date: local_date).sum(:seconds)) / 60
        fail_with(:minutes, "can't be added: #{local_date.iso8601} is already at the daily cap of #{StaffSimulation.max_minutes} minutes") if room < 1
        credit = [ whole_minutes, room ].min
        entry = put(direction: "add", date: local_date, minutes: credit, token: token, hackatime_project: project_name)
        next Outcome.new(status: :duplicate, seconds: 0, days: 0, capped: false) unless entry

        resettled = StaffSimulation.resettle!(staff, local_date)
        audit("time_simulated", mode: "add", local_date: local_date, seconds: entry.seconds, requested_seconds: whole_minutes * 60,
                                entry_id: entry.id, resettled: resettled)
        Outcome.new(status: :applied, seconds: entry.seconds, days: 1, capped: credit < whole_minutes)
      end
    end

    def fill!
      check { check_days; check_no_waiting_ship }
      locked do
        threshold = Game::Config.current.quick_seconds
        cap = Hours::Config.current.daily_cap_seconds
        name = nil
        written = fill_dates.filter_map do |day|
          short = threshold - Hours::Totals.seconds_for_date(staff, day)
          minutes = (short + 59) / 60
          room = cap - HourEntry.where(user_id: staff.id, local_date: day).sum(:seconds)
          next unless short.positive? && room >= minutes * 60

          name ||= project_name
          put(direction: "add", date: day, minutes: minutes, token: derived("fill", day), hackatime_project: name)
        end
        next Outcome.new(status: :nothing, seconds: 0, days: 0, capped: false) if written.empty?

        first, last = written.map(&:local_date).minmax
        resettled = StaffSimulation.resettle!(staff, first)
        audit("time_simulated", mode: "fill", days: day_count, entry_count: written.size, seconds: written.sum(&:seconds),
                                first_date: first, last_date: last, resettled: resettled)
        Outcome.new(status: :applied, seconds: written.sum(&:seconds), days: written.size, capped: false)
      end
    end

    def reset!
      check { nil }
      locked do
        open = StaffSimulation.open_seconds(staff)
        removed = StaffSimulation.remove_made_up_link!(staff)
        if open.empty?
          audit("simulated_time_removed", entry_count: 0, seconds: 0, link_removed: true) if removed
          next Outcome.new(status: removed ? :applied : :nothing, seconds: 0, days: 0, capped: false)
        end

        open.each do |(day, name), seconds|
          put(direction: "subtract", date: day, minutes: seconds / 60, token: derived("reset", day, name), hackatime_project: name) ||
            fail_with(:token, "was already used for a reset; reload the page and try again")
        end
        first, last = open.keys.map(&:first).minmax
        resettled = StaffSimulation.resettle!(staff, first)
        audit("simulated_time_removed", entry_count: open.size, seconds: open.values.sum, first_date: first, last_date: last,
                                        link_removed: removed, resettled: resettled)
        Outcome.new(status: :applied, seconds: open.values.sum, days: open.keys.map(&:first).uniq.size, capped: false)
      end
    end

    # The dates a fill covers: the last `days` days up to today, none before your first counted date.
    def fill_dates
      first = [ today - (day_count - 1), Hours::Days.first_counted_date(staff) ].max
      (first..today).to_a
    end

    private

    def check
      errors.clear
      errors.add(:base, "Simulated time is for staff only.") unless staff&.admin?
      errors.add(:token, "is missing; reload the page and try again") unless token.to_s.match?(TOKEN_FORMAT)
      yield if errors.empty?
      raise Invalid, self if errors.any?
    end

    def check_minutes
      max = StaffSimulation.max_minutes
      errors.add(:minutes, "must be a whole number from 1 to #{max}") unless whole_minutes&.between?(1, max)
    end

    def check_date
      if local_date.nil?
        errors.add(:date, "must be a date, like #{today.iso8601}")
      elsif !local_date.between?(earliest_date, today)
        errors.add(:date, "must be from #{earliest_date.iso8601} to #{today.iso8601} (your time zone)")
      end
    end

    def check_target = (errors.add(:target, "must be your active project or nothing") unless TARGETS.include?(target.presence || "project"))

    # A ship of yours waiting for review is paid its streak bonus from your settled days when it is approved, and an add or a fill
    # re-settles them with the simulated time in: so neither is allowed until the review is done (or the ship is withdrawn).
    def check_no_waiting_ship
      return unless Ship.waiting.exists?(user_id: staff.id)

      errors.add(:base, "You have a ship waiting for review. Its streak bonus is worked out from your settled days, so simulated time can't go on until it has been reviewed or withdrawn.")
    end

    def check_days = (errors.add(:days, "must be a whole number from 1 to #{MAX_BACK_DAYS}") unless day_count&.between?(1, MAX_BACK_DAYS))

    def locked(&) = staff.with_lock(&)

    def fail_with(attribute, message)
      errors.add(attribute, message)
      raise Invalid, self
    end

    def project_name = (target.presence || "project") == "project" ? StaffSimulation.hackatime_project_for(staff) : nil

    # One ledger row through the HoursAdjustment path; its problems become this form's. nil when that row's token was already used (the same
    # request again), so nothing new is counted.
    def put(**attributes)
      outcome = AdminUsers::SimulatedHours.new(staff: staff, **attributes, date: attributes[:date].iso8601, minutes: attributes[:minutes].to_s).apply!
      outcome.duplicate? ? nil : outcome.record
    rescue AdminUsers::Adjustment::Invalid => error
      error.adjustment.errors.full_messages.each { |message| errors.add(:base, message) }
      raise Invalid, self
    end

    # A token for one row of a fill or a reset, made from the request's token (a repeated request makes the same keys).
    def derived(*parts) = Digest::SHA256.hexdigest([ token, *parts ].join(":"))[0, 32]

    def audit(action, **metadata)
      AdminAudit.record!(actor: staff, action: action, subject: staff, metadata: metadata.compact)
    end
  end
end
