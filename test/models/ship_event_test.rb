require "test_helper"
require_relative "../support/ship_events_helper"

class ShipEventTest < ActiveSupport::TestCase
  include ShipEventsHelper

  test "a valid event saves, with the goal defaulting to five hours" do
    ensure_event_prize!
    event = ShipEvent.create!(key: "ship_week_1", name: "Ship week", starts_at: EVENT_START, ends_at: EVENT_END, prize_key: "event_sticker")
    assert_equal 18_000, event.goal_seconds
    assert_equal 5.0, event.goal_hours
    assert_equal "event_sticker:ship_week_1", event.order_key
    assert_equal "event_sticker", event.prize.key
  end

  test "the key is a short slug and unique" do
    make_event
    assert_not ShipEvent.new(key: "Ship Week", name: "x", starts_at: EVENT_END + 1.day, ends_at: EVENT_END + 2.days, prize_key: "event_sticker").valid?
    duplicate = ShipEvent.new(key: "ship_week_1", name: "x", starts_at: EVENT_END + 1.day, ends_at: EVENT_END + 2.days, prize_key: "event_sticker")
    assert_not duplicate.valid?
    assert_includes duplicate.errors.full_messages.join, "already used"
  end

  test "it has to end after it starts and have a positive goal" do
    assert_not ShipEvent.new(key: "a", name: "x", starts_at: EVENT_END, ends_at: EVENT_START, prize_key: "event_sticker").valid?
    assert_not ShipEvent.new(key: "a", name: "x", starts_at: EVENT_START, ends_at: EVENT_START, prize_key: "event_sticker").valid?
    assert_not ShipEvent.new(key: "a", name: "x", starts_at: EVENT_START, ends_at: EVENT_END, goal_seconds: 0, prize_key: "event_sticker").valid?
  end

  test "only one event can run at a time: overlapping windows are refused, back to back ones are fine" do
    make_event
    overlap = ShipEvent.new(key: "second", name: "Second", starts_at: EVENT_END - 1.day, ends_at: EVENT_END + 3.days, prize_key: "event_sticker")
    assert_not overlap.valid?
    assert_match(/Only one event can run at a time/, overlap.errors.full_messages.to_sentence)
    assert ShipEvent.new(key: "second", name: "Second", starts_at: EVENT_END, ends_at: EVENT_END + 3.days, prize_key: "event_sticker").valid?
  end

  test "an event can only give an event prize, never a paid item or the free sticker" do
    %w[tshirt signup_sticker nothing_here].each do |key|
      event = ShipEvent.new(key: "x", name: "x", starts_at: EVENT_START, ends_at: EVENT_END, prize_key: key)
      assert_not event.valid?, key
      assert event.errors[:prize_key].any?, key
    end
  end

  test "the database refuses a window that ends before it starts and a goal of zero" do
    assert_raises(ActiveRecord::StatementInvalid) { ShipEvent.new(key: "a", name: "x", starts_at: EVENT_END, ends_at: EVENT_START, prize_key: "event_sticker").save!(validate: false) }
    assert_raises(ActiveRecord::StatementInvalid) { ShipEvent.new(key: "a", name: "x", starts_at: EVENT_START, ends_at: EVENT_END, goal_seconds: 0, prize_key: "event_sticker").save!(validate: false) }
  end

  test "current is the latest event that has started, and nothing before the first one" do
    assert_nil ShipEvent.current
    first = make_event
    later = make_event(key: "ship_week_2", starts_at: EVENT_END + 1.day, ends_at: EVENT_END + 8.days)
    assert_nil ShipEvent.current(now: EVENT_START - 1.second)
    assert_equal first, ShipEvent.current(now: EVENT_START)
    assert_equal first, ShipEvent.current(now: EVENT_END + 12.hours), "an ended event stays the current one until the next starts: claiming stays open"
    assert_equal later, ShipEvent.current(now: EVENT_END + 1.day)
  end

  test "the window is open at the start and closed at the end" do
    event = make_event
    assert event.upcoming?(EVENT_START - 1.second)
    assert event.running?(EVENT_START)
    assert event.running?(EVENT_END - 1.second)
    assert event.ended?(EVENT_END)
    assert_not event.running?(EVENT_END)
  end
end
