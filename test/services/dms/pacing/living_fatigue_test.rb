require "test_helper"
require_relative "../../../support/pacing_helper"

# The living message (Dms::Pacing::Living), Recheck, the player's level (Fatigue) and the buttons pacing adds (Dms::ButtonHandler).
class Dms::Pacing::LivingFatigueTest < ActiveSupport::TestCase
  include PacingHelper

  WED = Time.utc(2026, 12, 9)

  setup do
    seed_pacing
    @user = pacing_player
    connect_hackatime(@user)
    travel_to WED + 12.hours
  end

  teardown { travel_back }

  def at(hour, minute = 0) = WED + hour.hours + minute.minutes

  def card!(key, at:, subject: SecureRandom.hex(3), **attrs)
    message = DmMessage.find_by(key: key) || DmMessage.create!(key: key, name: key.humanize, trigger: "scheduled", enabled: false, lane: key == "intro" ? "delight" : "comfort")
    DmSend.create!({ user: @user, dm_message: message, dm_variant: message.variants.first, subject_key: subject, status: "sent", sent_at: at, slack_channel: "D1", slack_ts: "#{at.to_i}.0001",
                     vars: { "project" => "Space Farm", "uncommitted_text" => "1 hour", "date" => at.to_date.iso8601, "step" => 1 } }.merge(attrs))
  end

  def living(&block)
    with_env("NOTIFICATIONS_ENABLED" => "true") { stub_method(Notifications::Slack, :adapter, -> { adapter }, &block) }
  end

  # --- the living card ---

  test "a newer message strips the buttons of an older live card" do
    old = card!("commit_reminder", at: at(9), subject: "commit:1:0:0")
    newer = card!("ship_reminder_dm", at: at(11))
    living { Dms::Pacing::Living.supersede(@user, except: newer, now: at(11, 1)) }
    assert_equal 1, adapter.updates.size
    assert_equal "Superseded by the message below.", adapter.updates.first[:text]
    assert_empty adapter.updates.first[:blocks].select { |block| block[:type] == "actions" }
    assert old.reload.retired_at
    assert_nil newer.reload.retired_at
  end

  test "a delight card made of pasted Block Kit keeps its look when superseded: only its buttons go" do
    cheer = DmMessage.find_by!(key: "cheer")
    variant = cheer.variants.first
    variant.update!(body: "Nice one, {name}", blocks: [ { "type" => "header", "text" => { "type" => "plain_text", "text" => "Nice one" } },
                              { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "*Go on*" },
                                "accessory" => { "type" => "button", "text" => { "type" => "plain_text", "text" => "Open" }, "url" => "https://x.example" } },
                              { "type" => "actions", "elements" => [ { "type" => "button", "text" => { "type" => "plain_text", "text" => "Keep them" }, "action_id" => "keep_alerts" } ] } ])
    old = card!("cheer", at: at(9), dm_variant: variant, vars: { "name" => "Sam", "dashboard_url" => "#{APP}/dashboard" })
    newer = card!("commit_reminder", at: at(11))
    living { Dms::Pacing::Living.supersede(@user, except: newer, now: at(11, 1)) }
    update = adapter.updates.sole
    assert_equal "Nice one, Sam", update[:text]
    assert_equal %w[header section], update[:blocks].map { |block| block[:type] }
    assert_equal "Nice one", update[:blocks].first[:text][:text]
    assert_not update[:blocks].second.key?(:accessory)
    assert old.reload.retired_at
  end

  test "a retired card is not edited twice, and the intro keeps its button for good" do
    intro = card!("intro", at: at(8))
    old = card!("commit_reminder", at: at(9), subject: "commit:1:0:0", retired_at: at(10))
    newer = card!("ship_reminder_dm", at: at(11))
    living { Dms::Pacing::Living.supersede(@user, except: newer, now: at(11, 1)) }
    assert_empty adapter.updates
    assert_nil intro.reload.retired_at
    assert old
  end

  test "a card is only marked retired when Slack took the edit" do
    old = card!("commit_reminder", at: at(9), subject: "commit:1:0:0")
    failing = NotificationsHelper::FakeAdapter.new(Notifications::Slack::Result.failure("ratelimited", retryable: true))
    with_env("NOTIFICATIONS_ENABLED" => "true") do
      stub_method(Notifications::Slack, :adapter, -> { failing }) { Dms::Pacing::Living.retire(old, text: "x", now: at(10)) }
    end
    assert_nil old.reload.retired_at
  end

  test "nothing is edited without the master switch, or with an adapter that does not deliver" do
    old = card!("commit_reminder", at: at(9), subject: "commit:1:0:0")
    newer = card!("ship_reminder_dm", at: at(11))
    stub_method(Notifications::Slack, :adapter, -> { adapter }) { Dms::Pacing::Living.supersede(@user, except: newer, now: at(11, 1)) }
    assert_empty adapter.updates
    quiet = NotificationsHelper::FakeAdapter.new(delivers: false)
    with_env("NOTIFICATIONS_ENABLED" => "true") do
      stub_method(Notifications::Slack, :adapter, -> { quiet }) { Dms::Pacing::Living.supersede(@user, except: newer, now: at(11, 1)) }
    end
    assert_empty quiet.updates
    assert_nil old.reload.retired_at
  end

  test "the commit card is edited in place when it has grown, at most every ten minutes" do
    coded(@user, from: at(8), minutes: 60)
    old = nil
    commit_off! { old = Dms::Pacing::State.new(@user, now: at(9)).next_step }
    card = card!("commit_reminder", at: at(9), subject: "commit:#{@project.id}:0:0", vars: Dms::CommitShipReminder.vars(@user, @project, old).deep_stringify_keys.merge("commit_url" => "https://battletown.example/dashboard?commit=1"))
    coded(@user, from: at(9), minutes: 35)
    state = Dms::Pacing::State.new(@user, now: at(10, 40))
    commit_off! { living { Dms::Pacing::Living.refresh(card, state) } }
    assert_equal 1, adapter.updates.size
    assert_includes adapter.updates.first[:text], "1 hour 35 minutes"
    assert card.reload.last_edited_at

    coded(@user, from: at(10, 40), minutes: 5)
    again = Dms::Pacing::State.new(@user, now: at(10, 45))
    commit_off! { living { Dms::Pacing::Living.refresh(card.reload, again) } }
    assert_equal 1, adapter.updates.size, "five minutes later: still inside the ten minute throttle"
  end

  # --- Recheck ---

  test "the commit card is no longer true once the player pressed I've committed" do
    card = card!("commit_reminder", at: at(9), subject: "commit:#{@project.id}:0:0")
    coded(@user, from: at(8), minutes: 70)
    pressed_committed(@user, at(9, 30))
    state = Dms::Pacing::State.new(@user, now: at(10))
    verdict = Dms::Pacing::Recheck.verdict(card, state)
    assert_not verdict.true_now
    assert_includes verdict.note, "Committed"
  end

  test "a ship card is no longer true after the ship, and the result says whether the full rate was kept" do
    coded(@user, from: at(5), minutes: 200)
    card = card!("ship_reminder_dm", at: at(9), subject: "ship:#{@project.id}:0:s1")
    shipped(@user, at(9, 30), 200 * 60)
    verdict = Dms::Pacing::Recheck.verdict(card, Dms::Pacing::State.new(@user, now: at(10)))
    assert_not verdict.true_now
    assert_includes verdict.note, "full rate"
  end

  test "a streak card is no longer true once the day counted, or on a later day" do
    card = card!("streak_saver", at: at(19, 30), subject: "streak_saver:2026-12-09")
    streak_of(@user, 2, through: at(12))
    code(@user, WED.to_date, 20)
    state = Dms::Pacing::State.new(@user, now: at(20))
    assert_not Dms::Pacing::Recheck.verdict(card, state).true_now
    assert_not Dms::Pacing::Recheck.verdict(card, Dms::Pacing::State.new(@user, now: at(20) + 1.day)).true_now
  end

  test "a delight is always still true" do
    card = card!("cheer", at: at(9), subject: "cheer:2026-12-09")
    assert Dms::Pacing::Recheck.verdict(card, Dms::Pacing::State.new(@user, now: at(10))).true_now
  end

  # --- fatigue ---

  def ignored!(count, start: WED - 10.days, key: "commit_reminder")
    count.times { |n| card!(key, at: start + n.days, subject: "ig:#{key}:#{start.to_i}:#{n}", slack_ts: nil, slack_channel: nil) }
  end

  test "five ignored comfort messages in a row make the level Quiet; one acted on sends the player straight back to normal" do
    ignored!(4)
    assert_equal :normal, Dms::Pacing::Fatigue.level(@user, now: WED)
    ignored!(1, start: WED - 5.days, key: "project_link")
    assert_equal :quiet, Dms::Pacing::Fatigue.level(@user, now: WED)
    card!("commit_reminder", at: WED - 3.days, subject: "acted", acted_at: WED - 3.days + 1.minute, action: "x")
    assert_equal :normal, Dms::Pacing::Fatigue.level(@user, now: WED)
  end

  test "seven ignored of the last ten also make it Quiet, when no run of five has formed" do
    pattern = %i[ignored ignored ignored ignored acted ignored ignored ignored acted acted] # newest first: four in a row, seven of ten
    pattern.each_with_index do |kind, n|
      extra = kind == :acted ? { clicked_at: WED - (n + 1).days + 1.minute } : {}
      card!("commit_reminder", at: WED - (n + 1).days, subject: "p#{n}", **extra)
    end
    assert_equal :quiet, Dms::Pacing::Fatigue.level(@user, now: WED)
  end

  test "a message still inside its time to be noticed is neither ignored nor acted on" do
    5.times { |n| card!("commit_reminder", at: WED + 12.hours - (n * 10).minutes - 5.minutes, subject: "fresh#{n}") }
    assert_equal :normal, Dms::Pacing::Fatigue.level(@user, now: WED + 12.hours)
  end

  test "the intro, the delights and held-out offers never count" do
    7.times { |n| card!("cheer", at: WED - (10 + n).days, subject: "c#{n}") }
    7.times { |n| card!("intro", at: WED - (20 + n).days, subject: "i#{n}") }
    7.times { |n| card!("commit_reminder", at: WED - (30 + n).days, subject: "h#{n}", status: "held_out", sent_at: nil) }
    assert_equal :normal, Dms::Pacing::Fatigue.level(@user, now: WED)
  end

  test "eight more ignored after Quiet began, or the player's own choice, make it Critical-only" do
    ignored!(13, start: WED - 20.days)
    assert_equal :critical_only, Dms::Pacing::Fatigue.level(@user, now: WED)
    DmSend.delete_all
    assert_equal :normal, Dms::Pacing::Fatigue.level(@user, now: WED)
    @user.update_columns(dm_critical_only_at: Time.current)
    assert_equal :critical_only, Dms::Pacing::Fatigue.level(@user, now: WED)
  end

  test "at the Quiet level the decider drops bumps and delights, and offers the critical-only choice once on the next message" do
    ignored!(5, start: WED - 12.days)
    coded(@user, from: at(5), minutes: 370)
    @user.hackatime_connection.update_columns(last_synced_at: at(13))
    send = decide_at(@user, at(13))
    assert_equal "ship_costing", send.dm_message.key, "critical still goes"
    assert send.vars[Dms::Pacing::Extras::OFFER]
    assert_equal "quiet", DmDecision.last.level
    assert_includes adapter.calls.last[:blocks].last[:elements].map { |e| e[:text][:text] }, "Only coin and streak alerts"
  end

  test "at the Critical-only level only the cost step and long streaks get through" do
    @user.update_columns(dm_critical_only_at: Time.current)
    coded(@user, from: at(7), minutes: 285)
    @user.hackatime_connection.update_columns(last_synced_at: at(12))
    decide_at(@user, at(12))
    assert_empty DmSend.joins(:dm_message).where(dm_messages: { key: %w[ship_reminder_dm commit_reminder] }),
                 "step 1 and the commit message wait for a player who asked for coin and streak alerts only"
    coded(@user, from: at(12), minutes: 80)
    @user.hackatime_connection.update_columns(last_synced_at: at(13, 25))
    assert_equal "ship_costing", decide_at(@user, at(13, 30)).dm_message.key
  end

  # --- the buttons ---

  def press(send, action, value: nil, slack_id: @user.slack_id)
    sample = SlackInteractions::Action.new(slack_user_id: slack_id, action_id: "dm:#{send.dm_message.key}:#{action}", value: { "t" => send.token, "v" => value }, response_url: nil, channel: "D1", message_ts: "1.2")
    stub_method(Notifications::Slack, :adapter, -> { adapter }) { Dms::ButtonHandler.call(sample) }
  end

  test "I'll ship later records the tap and answers in place with no buttons but the dashboard" do
    send = card!("ship_reminder_dm", at: at(11))
    press(send, "later", value: 1)
    assert_equal "later", send.reload.action
    assert_includes adapter.updates.last[:text], "check back in 2 hours"
  end

  test "Stop reminding me and the critical-only choice" do
    send = card!("ship_costing", at: at(11), vars: { "step" => 3 })
    press(send, "stop_cycle")
    assert_equal "stop_cycle", send.reload.action
    press(send, "critical_only")
    assert @user.reload.dms_critical_only?
    assert_includes adapter.updates.last[:text], "only message you about coins and streaks"
  end

  test "keeping things as they are changes nothing, and someone else's press does nothing" do
    send = card!("ship_costing", at: at(11), vars: { "step" => 3 })
    press(send, "keep_alerts")
    assert_not @user.reload.dms_critical_only?
    updates_before = adapter.updates.size
    assert_raises(SlackInteractions::WrongClicker) { press(send, "critical_only", slack_id: "UOTHER") }
    assert_not @user.reload.dms_critical_only?, "a press from someone else changes nothing"
    assert_equal updates_before, adapter.updates.size, "and edits nothing"
  end
end
