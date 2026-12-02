require_relative "bosses_helper"
require_relative "ships_test_support"

# Builders for the health bar's lighter segment (Bosses::Preview): people with coded hours that are not on any ship yet. Dates are fixed (inside
# week 1) so nothing depends on the clock.
module UnshippedHoursHelper
  include BossesHelper
  include ShipsTestSupport

  CODED_ON = Date.new(2026, 11, 14)

  # A player who signed up well before the event, so every date in the tests counts for them.
  def make_coder(key, **attributes)
    User.create!({ hca_uid: "ident!pv#{key}", email: "pv#{key}@private.example.org", display_name: "Real Name #{key}", slack_id: "U#{key.upcase}PV",
                   created_at: Time.utc(2026, 9, 14), signed_up_on: Date.new(2026, 9, 14), time_zone: "UTC", onboarded_at: Time.utc(2026, 9, 14),
                   onboarding_step: 6, prize_key: "tshirt", project_kind: "game", coding_days: 5, coding_time: "18:30" }.merge(attributes))
  end

  # A staff correction to the ledger: negative time on a date, for a Hackatime name (only an adjustment may be negative).
  def adjust(user, date, seconds, hackatime:)
    HourEntry.create!(user: user, local_date: date, seconds: seconds, source: "adjustment", note: "test", hackatime_project: hackatime,
                      idempotency_key: SecureRandom.hex(8))
  end

  # A new player with one project linked to a Hackatime project and `seconds` coded on it, not shipped. Returns the project.
  def unshipped_project(key, seconds: 2 * HOUR, on: CODED_ON, user: nil, hackatime: "pv-#{key}")
    user ||= make_coder(key)
    project = make_project(user, name: "Project #{key}", hackatime: hackatime)
    code(user, on, seconds, hackatime: hackatime)
    project
  end

  # `count` such projects, each with `seconds` coded (the segment stays hidden below boss.preview.min_projects, 3).
  def unshipped_projects(count, seconds: 2 * HOUR, prefix: "u")
    Array.new(count) { |index| unshipped_project("#{prefix}#{index}", seconds: seconds) }
  end
end
