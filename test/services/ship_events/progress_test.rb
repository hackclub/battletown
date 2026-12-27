require "test_helper"
require_relative "../../support/ship_events_helper"

class ShipEventsProgressTest < ActiveSupport::TestCase
  include ShipEventsHelper

  setup do
    @user = users(:onboarded)
    @event = make_event
    Flipper.enable(:ship_event)
  end

  # --- the flag and the event ---

  test "with the flag off there is nothing, and no event row is read" do
    Flipper.disable(:ship_event)
    make_event_ship(@user, coded: 5 * 3600)
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { assert_nil progress_for(@user) }
    assert_empty queries.grep(/ship_events|ship_event_grants/), "a dark feature must not touch its tables"
  end

  test "the flag can be on for staff only (the admins group), so staff see it first" do
    Flipper.disable(:ship_event)
    Flipper.enable_group(:ship_event, :admins)
    assert_nil progress_for(@user)
    ENV["ADMIN_HCA_UIDS"] = @user.hca_uid
    assert_kind_of ShipEvents::Progress, progress_for(@user)
  end

  test "there is nothing before the event starts, and nothing when there is no event" do
    assert_nil progress_for(@user, now: EVENT_START - 1.second)
    @event.destroy
    assert_nil progress_for(@user)
  end

  # --- what counts: the submit window ---

  test "a ship submitted one second before the start counts nothing, at the start it counts" do
    make_event_ship(@user, coded: 3600, submitted_at: EVENT_START - 1.second)
    assert_equal 0, progress_for(@user).shipped_seconds
    make_event_ship(@user, coded: 1800, submitted_at: EVENT_START)
    assert_equal 1800, progress_for(@user).shipped_seconds
  end

  test "a ship submitted one second before the end counts, at the end it does not" do
    make_event_ship(@user, coded: 3600, submitted_at: EVENT_END - 1.second)
    assert_equal 3600, progress_for(@user, now: EVENT_END - 1.second).shipped_seconds
    make_event_ship(@user, coded: 1800, submitted_at: EVENT_END)
    assert_equal 3600, progress_for(@user, now: EVENT_END - 1.second).shipped_seconds
  end

  test "waiting and approved ships both count the hours that were shipped, not the hours approved" do
    make_event_ship(@user, status: "submitted", coded: 7200)
    make_event_ship(@user, status: "approved", coded: 7200, approved: 3600)
    assert_equal 7200 + 7200, progress_for(@user).shipped_seconds
  end

  test "every shipped hour counts whatever the review said" do
    %w[submitted approved rejected changes_needed].each { |status| make_event_ship(@user, status: status, coded: 3600) }
    assert_equal 4 * 3600, progress_for(@user).shipped_seconds
  end

  test "a rejected or sent-back ship of 5 hours earns the sticker" do
    make_event_ship(@user, status: "rejected", coded: 5 * 3600)
    make_event_ship(users(:new_user), status: "changes_needed", coded: 5 * 3600)
    assert_equal %i[earned earned], [ @user, users(:new_user) ].map { |user| progress_for(user).state }
  end

  test "drafts and withdrawn ships count nothing" do
    %w[draft withdrawn].each { |status| make_event_ship(@user, status: status, coded: 5 * 3600) }
    assert_equal [ 0, :open ], [ progress_for(@user).shipped_seconds, progress_for(@user).state ]
  end

  test "a ship sent back and shipped again counts its hours once, plus what was added" do
    first = make_event_ship(@user, status: "changes_needed", coded: 3 * 3600)
    make_event_ship(@user, status: "changes_needed", coded: 3 * 3600, project: first.project, submitted_at: first.submitted_at + 1.hour)
    assert_equal 3 * 3600, progress_for(@user).shipped_seconds
    make_event_ship(@user, status: "submitted", coded: 4 * 3600, project: first.project, submitted_at: first.submitted_at + 2.hours)
    assert_equal 4 * 3600, progress_for(@user).shipped_seconds
    make_event_ship(@user, status: "submitted", coded: 1800, project: first.project, submitted_at: first.submitted_at + 3.hours)
    assert_equal 4 * 3600 + 1800, progress_for(@user).shipped_seconds, "a later ship on the same day holds other hours"
  end

  test "a sent-back ship whose hours stay spent adds to the next ship" do
    first = make_event_ship(@user, status: "changes_needed", coded: 3 * 3600)
    first.update_columns(hours_spent: true)
    make_event_ship(@user, status: "submitted", coded: 2 * 3600, project: first.project, submitted_at: first.submitted_at + 1.hour)
    assert_equal 5 * 3600, progress_for(@user).shipped_seconds
  end

  test "other people's ships count nothing" do
    make_event_ship(users(:new_user), coded: 5 * 3600)
    assert_equal 0, progress_for(@user).shipped_seconds
  end

  test "a ship submitted in the window earns it at once, and its review after the event changes nothing" do
    ship = make_event_ship(@user, status: "submitted", coded: 5 * 3600, submitted_at: EVENT_END - 1.hour)
    assert_equal :earned, progress_for(@user, now: EVENT_END + 1.day).state
    ship.update!(status: "approved", approved_seconds: 3 * 3600, reviewed_at: EVENT_END + 2.days)
    assert_equal :earned, progress_for(@user, now: EVENT_END + 3.days).state
  end

  test "a ship sent back still counts when it is shipped again after the end" do
    first = make_event_ship(@user, status: "changes_needed", coded: 5 * 3600)
    make_event_ship(@user, status: "submitted", coded: 6 * 3600, project: first.project, submitted_at: EVENT_END + 1.hour)
    assert_equal 5 * 3600, progress_for(@user, now: EVENT_END + 2.days).shipped_seconds
  end

  # --- the states ---

  test "open: running, goal not reached" do
    make_event_ship(@user, coded: 2 * 3600 + 1800)
    progress = progress_for(@user)
    assert_equal :open, progress.state
    assert_equal 9000, progress.shipped_seconds
  end

  test "earned: shipped hours reach the goal with nothing approved, exactly at the goal, and a second before is not enough" do
    make_event_ship(@user, status: "submitted", coded: 5 * 3600 - 1)
    assert_equal :open, progress_for(@user).state
    make_event_ship(@user, status: "submitted", coded: 1)
    assert_equal :earned, progress_for(@user).state
  end

  test "earned: waiting and approved ships add up, and a reviewer who approves fewer hours takes nothing away" do
    make_event_ship(@user, status: "approved", coded: 3 * 3600, approved: 1800)
    make_event_ship(@user, status: "submitted", coded: 2 * 3600)
    assert_equal :earned, progress_for(@user).state
  end

  test "earned: a staff grant counts, with no ships at all" do
    ShipEventGrant.create!(ship_event: @event, user: @user, granted_by: users(:new_user))
    progress = progress_for(@user)
    assert_equal :earned, progress.state
    assert progress.granted?
  end

  test "claimed: an event sticker order for this event" do
    make_event_ship(@user, status: "approved", coded: 5 * 3600)
    make_claim(@user, @event)
    assert_equal :claimed, progress_for(@user).state
  end

  test "an order for a different event does not count as claimed" do
    make_event_ship(@user, status: "approved", coded: 5 * 3600)
    make_claim(@user, @event, key: "event_sticker:another")
    assert_equal :earned, progress_for(@user).state
  end

  # --- when `for` gives nothing ---

  test "after the end an open person has nothing to see, but earned and claimed people do" do
    assert_nil progress_for(@user, now: EVENT_END + 1.day), "open and over"
    make_event_ship(@user, status: "submitted", coded: 5 * 3600)
    assert_equal :earned, progress_for(@user, now: EVENT_END + 30.days).state, "earned stays until claimed"
    claim = make_claim(@user, @event, at: EVENT_END + 40.days)
    assert_equal :claimed, progress_for(@user, now: claim.created_at + 1.day).state
    assert_nil progress_for(@user, now: claim.created_at + 4.days), "claimed is hidden after a few days"
  end

  # --- the words ---

  test "progress text and words, capped at the goal" do
    make_event_ship(@user, coded: 2 * 3600 + 1800)
    progress = progress_for(@user)
    assert_equal "2h 30m of 5h", progress.progress_text
    assert_equal "2 hours 30 minutes of 5 hours", progress.progress_words
    assert_equal "5 hours", progress.goal_words
    make_event_ship(@user, coded: 7 * 3600)
    assert_equal "5h of 5h", progress_for(@user).progress_text
  end

  test "progress text with nothing shipped, under an hour, and one hour" do
    assert_equal "0m of 5h", progress_for(@user).progress_text
    assert_equal "0 minutes of 5 hours", progress_for(@user).progress_words
    make_event_ship(@user, coded: 2700)
    assert_equal "45m of 5h", progress_for(@user).progress_text
    make_event_ship(@user, coded: 900)
    assert_equal "1 hour of 5 hours", progress_for(@user).progress_words
  end

  test "the line says shipped out of the goal, with the days left" do
    now = EVENT_START + 2.days
    progress = progress_for(@user, now: now)
    assert_equal "Limited sticker", progress.line_title
    assert_equal "0m shipped out of 5h · 5 days left", progress.line_sub
    make_event_ship(@user, coded: 2 * 3600 + 1800)
    progress = progress_for(@user, now: now)
    assert_equal "2h 30m shipped out of 5h", progress.shipped_text
    assert_equal "2 hours 30 minutes shipped out of 5 hours", progress.shipped_words
    assert_equal "2h 30m shipped out of 5h · 5 days left", progress.line_sub
    assert_equal "Limited sticker: 2 hours 30 minutes shipped out of 5 hours, 5 days left. Open details.", progress.line_words
  end

  test "the line, earned and claimed" do
    make_event_ship(@user, status: "submitted", coded: 5 * 3600)
    progress = progress_for(@user)
    assert_equal [ "Your limited sticker is ready", "Tap to claim it" ], [ progress.line_title, progress.line_sub ]
    assert_equal "Limited sticker ready to claim. Open details.", progress.line_words
    make_claim(@user, @event)
    progress = progress_for(@user)
    assert_equal [ "Sticker claimed", "It is on its way" ], [ progress.line_title, progress.line_sub ]
  end

  test "the pop-up says what to do, what you get and by when, from the real end date in Eastern time" do
    progress = progress_for(@user)
    assert_equal "Ship 5 hours by Sun, Dec 27 and we send you a limited-edition Battletown sticker.", progress.popup_lead
    midnight = @event.tap { |event| event.update!(ends_at: Time.utc(2026, 12, 25, 5, 0, 0)) } # Dec 25, 00:00 in New York: the last day is the 24th
    assert_equal "Thu, Dec 24", progress_for(@user, event: midnight).ends_on_words
    make_event_ship(@user, status: "submitted", coded: 5 * 3600)
    assert_equal "You shipped 5 hours. Your limited-edition Battletown sticker is ready to claim.", progress_for(@user).popup_lead
  end

  test "the pop-up does not say a person staff granted it to shipped the goal" do
    ShipEventGrant.create!(ship_event: @event, user: @user, granted_by: users(:new_user))
    assert_equal "Your limited-edition Battletown sticker is ready to claim.", progress_for(@user).popup_lead
  end

  test "time left in words, and nil after the end" do
    assert_equal "6 days left", progress_for(@user, now: EVENT_START + 1.day).time_left_words.then { |words| words }
    assert_equal "1 day left", progress_for(@user, now: EVENT_END - 25.hours).time_left_words
    assert_equal "6 hours left", progress_for(@user, now: EVENT_END - 6.hours).time_left_words
    assert_equal "1 hour left", progress_for(@user, now: EVENT_END - 90.minutes).time_left_words
    assert_equal "Less than an hour left", progress_for(@user, now: EVENT_END - 10.minutes).time_left_words
    make_event_ship(@user, status: "submitted", coded: 5 * 3600)
    assert_nil progress_for(@user, now: EVENT_END + 1.hour).time_left_words
  end

  test "the live payload is a small hash of plain values" do
    make_event_ship(@user, coded: 3600)
    payload = progress_for(@user).live_payload
    assert_equal({ state: "open", key: "ship_week_1", name: "Ship week", shipped: 3600, goal: 18_000, text: "1h of 5h", label: "1 hour of 5 hours" }, payload.slice(:state, :key, :name, :shipped, :goal, :text, :label))
    assert_equal({ title: "Limited sticker", sub: "1h shipped out of 5h · 5 days left", shipped_text: "1h shipped out of 5h" }, payload.slice(:title, :sub, :shipped_text))
    assert_match(/shipped out of 5 hours/, payload[:words])
    assert_equal "5 days left", payload[:time_left]
  end

  # --- require_earned! ---

  test "require_earned! raises a message to show unless earned" do
    error = assert_raises(ShipEvents::NotEarned) { progress_for(@user).require_earned! }
    assert_match(/Ship 5 hours to earn this sticker\. 5 hours to go\./, error.message)
    assert_kind_of Shop::Error, error
    make_event_ship(@user, status: "submitted", coded: 5 * 3600)
    assert_nil progress_for(@user).require_earned!
    make_claim(@user, @event)
    assert_raises(ShipEvents::AlreadyClaimed) { progress_for(@user).require_earned! }
  end

  # --- cheap enough for the live poll ---

  test "reading it costs two queries: the event and the person's standing" do
    make_event_ship(@user, coded: 3600)
    count = 0
    callback = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] || payload[:sql].match?(/flipper/i) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { progress_for(@user).live_payload }
    assert_operator count, :<=, 2
  end
end
