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

  test "a waiting ship counts its coded seconds, an approved ship its approved seconds" do
    make_event_ship(@user, status: "submitted", coded: 7200)
    make_event_ship(@user, status: "approved", coded: 7200, approved: 3600)
    progress = progress_for(@user)
    assert_equal 3600, progress.approved_seconds
    assert_equal 7200 + 3600, progress.shipped_seconds
  end

  test "drafts, rejected, sent-back and withdrawn ships count nothing" do
    %w[draft rejected changes_needed withdrawn].each { |status| make_event_ship(@user, status: status, coded: 3600) }
    progress = progress_for(@user)
    assert_equal 0, progress.shipped_seconds
    assert_equal :open, progress.state
  end

  test "other people's ships count nothing" do
    make_event_ship(users(:new_user), coded: 5 * 3600)
    assert_equal 0, progress_for(@user).shipped_seconds
  end

  test "a ship submitted in the window and approved after the event ended still counts" do
    ship = make_event_ship(@user, status: "submitted", coded: 5 * 3600, submitted_at: EVENT_END - 1.hour)
    assert_equal :in_review, progress_for(@user, now: EVENT_END + 1.day).state
    ship.update!(status: "approved", approved_seconds: 5 * 3600, reviewed_at: EVENT_END + 2.days)
    progress = progress_for(@user, now: EVENT_END + 3.days)
    assert_equal :earned, progress.state
    assert_equal 5 * 3600, progress.approved_seconds
  end

  test "a ship sent back for changes and shipped again after the end counts nothing the second time" do
    make_event_ship(@user, status: "changes_needed", coded: 5 * 3600)
    make_event_ship(@user, status: "submitted", coded: 5 * 3600, submitted_at: EVENT_END + 1.hour)
    assert_equal 0, progress_for(@user, now: EVENT_END + 2.days)&.shipped_seconds.to_i
  end

  # --- the states ---

  test "open: running, goal not reached even counting waiting ships" do
    make_event_ship(@user, coded: 2 * 3600 + 1800)
    progress = progress_for(@user)
    assert_equal :open, progress.state
    assert_equal 9000, progress.shipped_seconds
    assert_equal 0, progress.approved_seconds
  end

  test "in review: the goal is reached counting waiting ships, approved alone is short" do
    make_event_ship(@user, status: "approved", coded: 3 * 3600)
    make_event_ship(@user, status: "submitted", coded: 2 * 3600)
    progress = progress_for(@user)
    assert_equal :in_review, progress.state
    assert_equal 3 * 3600, progress.approved_seconds
  end

  test "earned: approved seconds reach the goal, exactly at the goal too, and a second before is not enough" do
    make_event_ship(@user, status: "approved", coded: 5 * 3600 - 1)
    assert_equal :open, progress_for(@user).state
    make_event_ship(@user, status: "approved", coded: 1, approved: 1)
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

  test "after the end an open person has nothing to see, but in review, earned and claimed people do" do
    assert_nil progress_for(@user, now: EVENT_END + 1.day), "open and over"
    make_event_ship(@user, status: "submitted", coded: 5 * 3600)
    assert_equal :in_review, progress_for(@user, now: EVENT_END + 1.day).state
    Ship.where(user: @user).update_all(status: "approved", approved_seconds: 5 * 3600, reviewed_at: EVENT_END)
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

  test "the line says shipped out of the goal, with the days left, in every state" do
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
    make_event_ship(@user, coded: 3 * 3600)
    progress = progress_for(@user, now: now)
    assert_equal :in_review, progress.state
    assert_equal "5h shipped, waiting for review · 5 days left", progress.line_sub
    assert_equal "Limited sticker", progress.line_title
    assert_equal "5h shipped, waiting for review", progress_for(@user, now: EVENT_END + 1.hour).line_sub
  end

  test "the line, earned and claimed" do
    make_event_ship(@user, status: "approved", coded: 5 * 3600)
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
    assert_match(/\AOnly hours you ship before the end count/, progress.popup_rule)
    midnight = @event.tap { |event| event.update!(ends_at: Time.utc(2026, 12, 25, 5, 0, 0)) } # Dec 25, 00:00 in New York: the last day is the 24th
    assert_equal "Thu, Dec 24", progress_for(@user, event: midnight).ends_on_words
    make_event_ship(@user, status: "submitted", coded: 5 * 3600)
    assert_match(/\AYou shipped 5 hours\. Once a reviewer approves them/, progress_for(@user).popup_lead)
    assert_equal "None of your hours are approved yet. The sticker is yours once all 5 hours are approved.", progress_for(@user).popup_rule
  end

  test "in review with some hours approved, the rule says how many" do
    make_event_ship(@user, status: "approved", coded: 2 * 3600, approved: 2 * 3600)
    make_event_ship(@user, status: "submitted", coded: 3 * 3600)
    progress = progress_for(@user)
    assert_equal :in_review, progress.state
    assert_equal "2h approved so far. The sticker is yours once all 5 hours are approved.", progress.popup_rule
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
    assert_equal({ state: "open", key: "ship_week_1", name: "Ship week", shipped: 3600, approved: 0, goal: 18_000, text: "1h of 5h", label: "1 hour of 5 hours" }, payload.slice(:state, :key, :name, :shipped, :approved, :goal, :text, :label))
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
    error = assert_raises(ShipEvents::NotEarned) { progress_for(@user).require_earned! }
    assert_match(/waiting for review/, error.message)
    Ship.where(user: @user).update_all(status: "approved", approved_seconds: 5 * 3600, reviewed_at: Time.current)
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
