require "test_helper"
require_relative "../../support/ship_events_helper"

# Dms::Health: the three DM health numbers on /admin/messages.
class Dms::HealthTest < ActiveSupport::TestCase
  include ShipEventsHelper

  NOON = Time.utc(2026, 12, 16, 17) # 12:00 Eastern, so every instant used below falls on the date it reads as in Eastern time
  TODAY = AdminClock.today(NOON)

  setup { travel_to NOON }
  teardown { travel_back }

  def person = User.create!(hca_uid: "dh-#{SecureRandom.hex(4)}", time_zone: "UTC")

  def slack_dm(user, at, status: "sent", kind: "daily_reminder", channel: "slack_dm")
    Notification.create!(user: user, kind: kind, channel: channel, status: status, scheduled_for: at, due_at: at, sent_at: (at if status == "sent"), idempotency_key: SecureRandom.hex(8),
                         subject_id: (user.id if Notification::EVENT_KINDS.include?(kind)))
  end

  def ladder(user, at, key: "ship_reminder_dm", test: false, **attrs)
    message = DmMessage.find_by(key: key) || DmMessage.create!(key: key, name: key.humanize, trigger: Dms::Triggers.names.first, audience: "everyone", lane: "comfort", cooldown_hours: 0)
    DmSend.create!({ user: user, dm_message: message, subject_key: "s#{SecureRandom.hex(3)}", status: "sent", sent_at: at, created_at: at, test: test }.merge(attrs))
  end

  test "an empty database gives fourteen days of zeros" do
    result = Dms::Health.call(today: TODAY)
    assert_equal Dms::Health::DAYS, result.volume.size
    assert_equal TODAY, result.volume.last.date
    assert result.volume.all? { |day| [ day.people, day.messages, day.heavy ] == [ 0, 0, 0 ] }
    assert_equal({ muted: 0, critical_only: 0, opted_out: 0, limited: 0 }, result.totals)
  end

  test "messages per person counts sent Slack DMs from both systems, and who got three or more" do
    busy = person
    calm = person
    3.times { |i| slack_dm(busy, NOON - i.minutes, kind: i.zero? ? "daily_reminder" : "returning_nudge") }
    slack_dm(calm, NOON - 1.hour)
    slack_dm(calm, NOON - 1.hour, status: "failed")
    slack_dm(calm, NOON - 1.hour, kind: "daily_reminder", channel: "email")
    slack_dm(calm, NOON - 1.day)
    staff = person
    staff.update_columns(analytics_excluded: true)
    slack_dm(staff, NOON - 1.hour)

    today = Dms::Health.call(today: TODAY).volume.last
    assert_equal [ 2, 4, 1 ], [ today.people, today.messages, today.heavy ]
    assert_in_delta 2.0, today.average
    assert_equal [ 1, 1, 0 ], Dms::Health.call(today: TODAY).volume[-2].then { |day| [ day.people, day.messages, day.heavy ] }
  end

  test "a ship-ladder DM counts as followed by a ship within 24 hours, not before and not later, and test sends never count" do
    quick = person
    late = person
    early = person
    ladder(quick, NOON - 3.days)
    make_event_ship(quick, submitted_at: NOON - 3.days + 5.hours)
    ladder(late, NOON - 3.days, key: "ship_last_call")
    make_event_ship(late, submitted_at: NOON - 3.days + 25.hours)
    ladder(early, NOON - 3.days, key: "ship_costing", clicked_at: NOON - 3.days, acted_at: NOON - 3.days, converted_at: NOON - 3.days)
    make_event_ship(early, submitted_at: NOON - 3.days - 1.hour)
    ladder(quick, NOON - 3.days, test: true)
    ladder(quick, NOON - 3.days, key: "cheer") # not a ladder message

    day = Dms::Health.call(today: TODAY).ship.find { |row| row.date == TODAY - 3 }
    assert_equal [ 3, 1, 1, 1, 1 ], [ day.sent, day.shipped, day.clicked, day.acted, day.converted ]
  end

  test "mutes count each kind on its day, and the running total counts a person once" do
    both = person
    both.update_columns(dm_muted_at: NOON - 2.days, dm_critical_only_at: NOON - 1.day)
    ladder(both, NOON - 1.day, opted_out_at: NOON - 1.day)
    critical = person
    critical.update_columns(dm_critical_only_at: NOON - 1.day)
    old = person
    old.update_columns(dm_muted_at: NOON - 30.days)
    ladder(person, NOON, opted_out_at: NOON, test: true)

    result = Dms::Health.call(today: TODAY)
    by_date = result.mutes.index_by(&:date)
    assert_equal [ 1, 0, 0 ], [ by_date[TODAY - 2].muted, by_date[TODAY - 2].critical_only, by_date[TODAY - 2].opted_out ]
    assert_equal [ 0, 2, 1 ], [ by_date[TODAY - 1].muted, by_date[TODAY - 1].critical_only, by_date[TODAY - 1].opted_out ]
    assert_equal [ 2, 3, 3 ], [ by_date[TODAY - 2].limited_total, by_date[TODAY - 1].limited_total, result.mutes.last.limited_total ]
    assert_equal({ muted: 2, critical_only: 2, opted_out: 1, limited: 3 }, result.totals)
  end
end
