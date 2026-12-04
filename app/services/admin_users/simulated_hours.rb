module AdminUsers
  # One dated entry of SIMULATED coded time on a staff member's OWN account (StaffSimulation::Change makes them, one per date). It is the
  # HoursAdjustment path (the one-time token, the person's row lock, a new `adjustment` row in the hours ledger, never an edit) with these
  # differences:
  # - it is only for your own account, and only while you are staff (an ordinary adjustment refuses your own account);
  # - the row is tagged `created_by` "staff:simulation:<your id>" (HourEntry.staff_simulation) and keeps the Hackatime project name the time
  #   counts toward, so the reset can take the same seconds back out of the same project's ship window;
  # - the reason is fixed (it says the time is not real), and an add may be dated in the last StaffSimulation::MAX_BACK_DAYS days only;
  # - it writes no audit row of its own: StaffSimulation::Change writes ONE per request (a fill makes up to 14 entries).
  class SimulatedHours < HoursAdjustment
    REASON = "Staff simulation: not real coding time".freeze

    attribute :hackatime_project, :string

    def initialize(staff:, **attributes)
      super(staff: staff, user: staff, **attributes, reason: REASON)
    end

    def idempotency_key = "staff_sim:#{token}"

    def created_by = StaffSimulation.created_by_for(staff)

    private

    def not_own_account
      errors.add(:base, "Simulated time only ever goes on your own account, while you are staff.") unless staff.id == user.id && staff.admin?
    end

    # An add stays inside the simulation window; a reset may take time back out of any date it was put on.
    def date_is_usable
      return errors.add(:date, "must be a date, like 2026-11-10") if local_date.nil?
      return unless add?

      earliest = StaffSimulation.earliest_date(user)
      today = Hours::Days.today(user)
      return if local_date.between?(earliest, today)

      errors.add(:date, "must be from #{earliest.iso8601} to #{today.iso8601} (your time zone)")
    end

    def write!
      Hours::Credit.call(user: user, seconds: seconds, source: "adjustment", idempotency_key: idempotency_key, local_date: local_date,
                         hackatime_project: hackatime_project.presence, note: reason, created_by: created_by).entry
    rescue Hours::Credit::Rejected => error
      errors.add(:base, "The hours ledger refused this: #{error.message}.")
      raise Invalid, self
    end
  end
end
