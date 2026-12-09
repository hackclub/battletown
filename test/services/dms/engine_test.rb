require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"

class Dms::EngineTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper

  NOON = Time.utc(2026, 12, 9, 12, 0)

  setup do
    @user = create_user
    @message = create_dm
    travel_to NOON
  end

  teardown { travel_back }

  def reason(user = @user, key: "cheer", subject_key: "day-1", now: Time.current) = Dms::Engine.check(user: user, key: key, subject_key: subject_key, now: now).last

  # --- the happy path ---

  test "offering queues a dm_send and one outbox row of kind dm whose subject is the send" do
    send = offer(@user)

    assert_equal "queued", send.status
    assert_not send.holdout
    assert_equal @message.variants.first, send.dm_variant
    assert_equal({ "name" => "Sam" }, send.vars)
    row = Notification.find(send.notification_id)
    assert_equal [ "dm", send.id, @user.id, "slack_dm", "pending" ], [ row.kind, row.subject_id, row.user_id, row.channel, row.status ]
  end

  test "buttons_vars are kept with the values, and a variant that needs one is renderable with them" do
    @message.variants.first.update!(buttons: [ DmsHelper::LINK_BUTTON ])
    assert_nil offer(@user)
    assert_empty DmSend.all

    send = offer(@user, buttons_vars: { project_id: 7 })
    assert_equal({ "name" => "Sam", "project_id" => 7 }, send.vars)
  end

  test "a variant that needs a value the caller did not give is not sent half empty" do
    assert_nil offer(@user, vars: {})
    assert_equal 0, Notification.where(kind: "dm").count
  end

  # --- skip rules ---

  test "an unknown or switched-off message offers nothing" do
    assert_nil offer(@user, "nope")
    @message.update!(enabled: false)
    assert_equal :disabled, reason
    assert_nil offer(@user)
    assert_empty DmSend.all
  end

  test "a person with no Slack id, not onboarded, muted or an admin gets nothing" do
    assert_equal :no_slack_id, reason(create_user(slack_id: nil))
    assert_equal :not_onboarded, reason(create_user(onboarded_at: nil))
    assert_equal :muted, reason(create_user(dm_muted_at: 1.day.ago))
    make_admin(@user) do
      assert_equal :admin, reason
      assert_nil offer(@user)
    end
    assert_nil reason
  end

  test "the audience is checked again" do
    stub_method(Dms::Audiences, :include?, ->(*) { false }) { assert_equal :audience, reason }
  end

  test "switching off the message's preference kind stops it" do
    @message.update!(preference_kind: "link_question")
    assert_nil reason
    Notifications::Preferences.update!(@user, { "link_question" => "0" })
    assert_equal :preference_off, reason
    assert_nil offer(@user)
  end

  test "the same subject is offered once; another subject is a new offer" do
    @message.update!(counts_toward_caps: false)
    assert offer(@user, subject_key: "day-1")
    assert_equal :already_offered, reason(subject_key: "day-1")
    assert_nil offer(@user, subject_key: "day-1")
    assert offer(@user, subject_key: "day-2")
    assert_equal 2, DmSend.count
  end

  test "a lost race on the unique subject index offers nothing and raises nothing" do
    @message.update!(counts_toward_caps: false)
    DmSend.create!(user: @user, dm_message: @message, subject_key: "day-1", status: "skipped")
    assert_equal :already_offered, reason(subject_key: "day-1") # skipped rows still hold the subject
  end

  test "the cooldown holds the message back for its hours, then lets it through" do
    @message.update!(cooldown_hours: 48, counts_toward_caps: false)
    assert offer(@user, subject_key: "a")
    travel_to NOON + 47.hours
    assert_equal :cooldown, reason(subject_key: "b")
    travel_to NOON + 49.hours
    assert_nil reason(subject_key: "b")
  end

  test "max_sends_per_user stops the message for good" do
    @message.update!(max_sends_per_user: 2, counts_toward_caps: false)
    offer(@user, subject_key: "a")
    offer(@user, subject_key: "b")
    assert_equal :max_sends, reason(subject_key: "c")
    assert_nil offer(@user, subject_key: "c")
  end

  test "a skipped or failed offer does not count toward the cooldown or max_sends_per_user" do
    @message.update!(max_sends_per_user: 1, cooldown_hours: 24, counts_toward_caps: false)
    DmSend.create!(user: @user, dm_message: @message, subject_key: "old", status: "skipped")
    DmSend.create!(user: @user, dm_message: @message, subject_key: "older", status: "failed")
    assert_nil reason(subject_key: "new")
  end

  test "a test send never counts" do
    @message.update!(max_sends_per_user: 1, cooldown_hours: 24)
    DmSend.create!(user: @user, dm_message: @message, subject_key: "t", status: "sent", sent_at: Time.current, test: true)
    assert_nil reason
  end

  # --- how often is not the engine's business ---

  test "the engine puts no global limit on how often a person is messaged: pacing is the decider's job (Dms::Pacing)" do
    create_dm(key: "streak", variants: [ { label: "plain", body: "Keep going" } ])
    offer(@user)
    assert_nil reason(key: "streak")
    assert offer(@user, "streak")
    assert_nil reason(subject_key: "another-day")
  end

  # --- holdout and variants ---

  test "a person in the holdout is recorded as held out and nothing is queued" do
    @message.update!(holdout_percent: 100)
    send = offer(@user)

    assert_equal [ "held_out", true, nil, nil ], [ send.status, send.holdout, send.dm_variant_id, send.notification_id ]
    assert_equal 0, Notification.where(kind: "dm").count
  end

  test "a held-out offer counts for the idempotency of the subject, so the comparison group meets the same limits" do
    @message.update!(holdout_percent: 100)
    offer(@user)
    assert_equal :already_offered, reason(subject_key: "day-1")
  end

  test "the winner is sent to everyone and nobody is held out" do
    @message.update!(holdout_percent: 100)
    @message.update!(winner_variant: @message.variants.first)
    assert_equal "queued", offer(@user).status
  end

  test "an assigned variant that is switched off or empty offers nothing" do
    @message.variants.first.update!(active: false)
    assert_nil offer(@user)
    assert_empty DmSend.all
  end

  test "the skip is logged by key and reason only" do
    logs = capture_logs { offer(@user, "nope") }
    assert_includes logs, "dms.skip key=nope reason=unknown_message"
    @message.update!(enabled: false)
    logs = capture_logs { offer(@user) }
    assert_includes logs, "dms.skip key=cheer reason=disabled"
    assert_not_includes logs, @user.slack_id
  end
end
