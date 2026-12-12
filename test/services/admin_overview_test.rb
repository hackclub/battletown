require "test_helper"
require_relative "../support/dau_support"

class AdminOverviewTest < ActiveSupport::TestCase
  include DauSupport

  NOW = Time.utc(2026, 11, 12, 15)

  setup { travel_to NOW }

  test "everything is zero, not an error, with nobody in the game" do
    people = AdminOverview.people(today: NOW.to_date)
    assert_equal AdminOverview::DAYS, people.days.size
    assert_equal people.days.last.date, NOW.to_date
    assert_operator people.total_users, :>=, people.onboarded
    assert_nothing_raised { AdminOverview.pipeline(today: NOW.to_date, week: nil) }
    assert_nothing_raised { AdminOverview.program(today: NOW.to_date) }
  end

  test "the sign-up day figure counts who coded 15 minutes on the day they signed up" do
    date = NOW.to_date - 2
    coder = User.create!(hca_uid: "d1-a-#{SecureRandom.hex(3)}", display_name: "A", email: "a-#{SecureRandom.hex(3)}@example.test", created_at: date.in_time_zone(AdminClock.zone_name) + 10.hours,
                         time_zone: "UTC", onboarded_at: NOW - 40.hours)
    User.create!(hca_uid: "d1-b-#{SecureRandom.hex(3)}", display_name: "B", email: "b-#{SecureRandom.hex(3)}@example.test", created_at: date.in_time_zone(AdminClock.zone_name) + 11.hours,
                 time_zone: "UTC", onboarded_at: NOW - 40.hours)
    link_hackatime(coder, "p")
    hackatime_time(coder, coder.created_at.to_date, 40 * MINUTE, project: "p")
    row = AdminOverview.people(today: NOW.to_date).day_one.find { |day| day.date == coder.created_at.to_date }
    assert_equal [ 2, 1 ], [ row.signed_up, row.coded ]
  end

  test "the sign-up day figure and the first-coded-day condition ignore time on Hackatime projects not linked to Battletown" do
    date = NOW.to_date - 2
    person = User.create!(hca_uid: "d1-u-#{SecureRandom.hex(3)}", display_name: "U", email: "u-#{SecureRandom.hex(3)}@example.test", created_at: date.in_time_zone(AdminClock.zone_name) + 10.hours,
                          time_zone: "UTC", onboarded_at: NOW - 40.hours)
    hackatime_time(person, person.created_at.to_date, 2 * 3600, project: "not-linked")
    row = AdminOverview.people(today: NOW.to_date).day_one.find { |day| day.date == person.created_at.to_date }
    assert_equal [ 1, 0 ], [ row.signed_up, row.coded ]
    assert_not User.where(id: person.id).where("EXISTS (#{AdminOverview.coded_day_sql})").exists?

    link_hackatime(person, "now-linked")
    hackatime_time(person, person.created_at.to_date, 40 * 60, project: "now-linked")
    row = AdminOverview.people(today: NOW.to_date).day_one.find { |day| day.date == person.created_at.to_date }
    assert_equal 1, row.coded
  end

  test "the warm task and its schedule are registered" do
    schedule = YAML.load_file(Rails.root.join("config/job_schedule.yml"), aliases: true)
    assert_equal 5, schedule.values.filter_map { |value| value.is_a?(Hash) ? value["admin:warm"] : nil }.first&.fetch("interval_minutes")
  end
end
