module Ships
  # Shipping closes when the program's last day is over (config/game.yml `onboarding.program_ends_on`, midnight Eastern, the same instant as the sale's `ships_by`).
  # After that only a project whose ship was sent back for changes can be shipped, once per send-back (Project#changes_needed_ship: a ship sent since answers it).
  # Armand, 2027-01-01. Ships::Submit enforces it; everything that invites a player to ship asks `closed_for?` too.
  module Deadline
    # Off in the test suite by default (test_helper): most tests ship on the real clock.
    mattr_accessor :enforced, default: true

    module_function

    def last_day = Onboarding::DailyTime.ends_on

    def passed?(now = Time.current)
      enforced && last_day.present? && now >= AdminClock.midnight(last_day + 1)
    end

    # `ships` are the project's ships when already loaded (id, status, reviewed_at and submitted_at are read); without them they are asked for, only after the deadline.
    def closed_for?(project, ships: nil, now: Time.current)
      return false unless passed?(now)

      (ships ? Project.decision_ship(ships, "changes_needed") : project.changes_needed_ship).nil?
    end

    def message = "Shipping closed on #{last_day.strftime('%B %-d')}. Only projects that need changes can still be shipped."
  end
end
