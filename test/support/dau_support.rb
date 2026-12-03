require "test_helper"

# Builders for the daily active people tests (AdminMetrics): who coded on a Hackatime project linked to one of their live Battletown projects
# (the HEADLINE, 15 minutes), and who used the platform (a day of presence, a secondary figure).
module DauSupport
  MINUTE = 60
  HEADLINE = 15 * MINUTE # admin.dau_min_coded_seconds

  # An onboarded person who signed up long before any test date (so the sign-up cutoff leaves their hours alone), in `zone`.
  def dau_person(label, zone: "UTC", onboarded: true, uid: nil)
    User.create!(hca_uid: uid || "dau-#{label}-#{SecureRandom.hex(3)}", display_name: "Secret Name #{label}", email: "#{label}.secret@example.test",
                 created_at: Time.utc(2026, 1, 1), time_zone: zone, onboarded_at: (Time.utc(2026, 1, 2) if onboarded))
  end

  # A project of the person's with the Hackatime project `name` linked to it. `status: "archived"` tucks the project away afterwards.
  def link_hackatime(user, name, status: "active")
    project = Project.create!(user: user, name: "Project #{name}", kind: "game")
    project.hackatime_links.create!(user_id: user.id, hackatime_project: name, link_method: "manual")
    project.update_columns(status: "archived", active: false) if status == "archived"
    project
  end

  # Time Hackatime reported for the person on a local date and Hackatime project (a ledger row with source "hackatime").
  def hackatime_time(user, date, seconds, project:)
    HourEntry.create!(user: user, local_date: date, seconds: seconds, source: "hackatime", hackatime_project: project, idempotency_key: SecureRandom.hex(8))
  end

  # The person used the platform that local day (what the controller writes once per person per day).
  def used_platform(user, date) = AnalyticsSiteDay.create!(user: user, day: date)

  # { date => headline daily active people }; the secondary figures are by_date(:visited) and by_date(:active_either).
  def active_by_date(today:, days: AdminMetrics::DAYS) = by_date(:active_users, today: today, days: days)

  def by_date(figure, today:, days: AdminMetrics::DAYS) = AdminMetrics.new(today: today, minimum_seconds: 900).daily(days).to_h { |day| [ day.date, day.public_send(figure) ] }
end
