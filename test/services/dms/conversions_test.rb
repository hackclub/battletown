require "test_helper"
require_relative "../../support/ported_dms_helper"

# Dms::Conversions: converted_at for each ported DM's goal, held-out rows included, in one place.
class Dms::ConversionsTest < ActiveSupport::TestCase
  include PortedDmsHelper

  YESTERDAY = TODAY - 1

  setup do
    seed_ported
    @user = player(prize_key: "tshirt")
    travel_to NOON
  end

  teardown { travel_back }

  def row(key, date: nil, holdout: false, at: NOON - 1.day, **attrs)
    message = dm_row(key)
    DmSend.create!({ user: @user, dm_message: message, dm_variant: (holdout ? nil : message.variants.first), subject_key: "s#{DmSend.count}",
                     status: holdout ? "held_out" : "sent", holdout: holdout, sent_at: (at unless holdout), created_at: at,
                     vars: ({ "date" => date.iso8601 } if date) || {} }.merge(attrs))
  end

  def convert = Dms::Conversions.call(@user, now: Time.current)

  test "a cheer converts when the NEXT local day counts, for sent and held-out rows alike" do
    code(@user, YESTERDAY, 20)
    sent = row("cheer", date: YESTERDAY)
    held = row("cheer", date: YESTERDAY, holdout: true)
    assert_equal 0, convert
    assert_nil sent.reload.converted_at

    code(@user, TODAY, 20)
    assert_equal 2, convert
    assert_equal [ NOON, NOON ], [ sent.reload.converted_at, held.reload.converted_at ]
    assert_equal 0, convert # marked once
  end

  test "a cheer is not converted by the day after the next, or by the same day" do
    code(@user, TODAY - 3, 20)
    old = row("cheer", date: TODAY - 3, at: NOON - 3.days)
    code(@user, TODAY - 1, 20) # two days later: not the next day
    assert_equal 0, convert
    assert_nil old.reload.converted_at

    same = row("cheer", date: TODAY)
    code(@user, TODAY, 20)
    convert
    assert_nil same.reload.converted_at
  end

  test "a streak saver converts when the day it was offered for counts" do
    sent = row("streak_saver", date: TODAY, at: NOON - 1.hour)
    held = row("streak_saver", date: TODAY, holdout: true, at: NOON - 1.hour)
    assert_equal 0, convert

    code(@user, TODAY, 20)
    assert_equal 2, convert
    assert sent.reload.converted_at && held.reload.converted_at
  end

  test "plugin setup converts at the first Hackatime hour entry within 48 hours, and not later" do
    sent = row("plugin_setup", date: TODAY, at: NOON - 3.days)
    HourEntry.create!(user: @user, source: "hackatime", hackatime_project: "p", seconds: 60, local_date: TODAY, idempotency_key: "late", recorded_at: NOON)
    assert_equal 0, convert # 72 hours after the offer: too late

    soon = row("plugin_setup", date: TODAY, at: NOON - 20.hours)
    early = HourEntry.create!(user: @user, source: "hackatime", hackatime_project: "p", seconds: 60, local_date: TODAY, idempotency_key: "ok", recorded_at: NOON - 5.hours)
    assert_equal 1, convert
    assert_equal early.recorded_at, soon.reload.converted_at
    assert_nil sent.reload.converted_at
  end

  test "a milestone converts on its click and not before" do
    sent = row("milestone_halfway")
    assert_equal 0, convert

    sent.update!(clicked_at: NOON - 1.hour)
    assert_equal 1, convert
    assert_equal sent.clicked_at, sent.reload.converted_at
  end

  test "it works while the message is switched off, ignores test sends and old offers, and never touches other messages" do
    sent = row("streak_saver", date: TODAY)
    test_send = row("streak_saver", date: TODAY, test: true)
    old = row("streak_saver", date: TODAY, at: NOON - 9.days)
    other = row("cheer", date: TODAY - 6, at: NOON - 6.days)
    code(@user, TODAY, 20)
    code(@user, TODAY - 5, 20)
    convert

    assert sent.reload.converted_at
    assert_nil test_send.reload.converted_at
    assert_nil old.reload.converted_at
    assert_nil other.reload.converted_at
  end

  test "it is a step in the after-sync list, first" do
    assert_equal Dms::Conversions, Dms::AfterSync::STEPS.first
  end
end
