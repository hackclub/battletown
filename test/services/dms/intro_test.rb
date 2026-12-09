require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"
require Rails.root.join("db/migrate/20261209150100_seed_intro_dm")

class Dms::IntroTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper

  NOON = Time.utc(2026, 12, 9, 12, 0)

  setup do
    DmMessage.where(key: "intro").destroy_all
    @user = create_user(prize_key: "tshirt")
    @cheer = create_dm(counts_toward_caps: false)
    travel_to NOON
  end

  teardown { travel_back }

  def seed_intro = ActiveRecord::Migration.suppress_messages { SeedIntroDm.new.up }

  def create_intro(enabled: true)
    create_dm(key: "intro", enabled: enabled, max_sends_per_user: 1, counts_toward_caps: false,
              variants: [ { label: "default", body: "Stay on track to get {goal}." } ])
  end

  test "while the intro is enabled another DM is held back and the intro is offered instead" do
    intro = create_intro

    assert_nil offer(@user)

    assert_equal [ "intro" ], DmSend.all.map { |s| s.dm_message.key }
    assert_equal "queued", DmSend.sole.status
    assert_equal({ "goal" => "your *#{Prize.find("tshirt").name}*" }, DmSend.sole.vars)
    assert_equal "Stay on track to get your *#{Prize.find("tshirt").name}*.", Dms::Content.for_send(DmSend.sole).text
    assert_not_nil intro
  end

  test "the skip is logged as intro_pending" do
    create_intro
    assert_includes capture_logs { offer(@user) }, "dms.skip key=cheer reason=intro_pending"
  end

  test "once the intro has been sent other DMs go through, and the intro is never offered twice" do
    create_intro
    offer(@user)
    DmSend.sole.update!(status: "sent", sent_at: NOON)

    assert offer(@user)
    assert_nil Dms::Intro.offer(@user)
    assert_equal 1, DmSend.joins(:dm_message).where(dm_messages: { key: "intro" }).count
  end

  test "while the intro is only queued, other DMs stay held back" do
    create_intro
    Dms::Intro.offer(@user)
    assert_nil offer(@user)
    assert_equal 0, DmSend.joins(:dm_message).where(dm_messages: { key: "cheer" }).count
  end

  test "with the intro switched off, or absent, the gate does not apply" do
    assert offer(@user, subject_key: "a")
    DmSend.delete_all
    create_intro(enabled: false)
    assert offer(@user, subject_key: "b")
    assert_equal [ "cheer" ], DmSend.all.map { |s| s.dm_message.key }
  end

  test "an intro that failed or was skipped for good does not hold the person's other DMs forever" do
    create_intro
    Dms::Intro.offer(@user)
    DmSend.sole.update!(status: "failed")
    assert offer(@user)
  end

  test "a muted person gets neither the intro nor anything else" do
    create_intro
    @user.mute_dms!
    assert_nil Dms::Intro.offer(@user)
    assert_nil offer(@user)
    assert_equal 0, DmSend.count
  end

  test "a person with no picked prize is still sent the intro, with 'your prize'" do
    create_intro
    @user.update_columns(prize_key: nil)
    send = Dms::Intro.offer(@user)
    assert send
    assert_equal({ "goal" => "your prize" }, send.vars)
    assert_equal "Stay on track to get your prize.", Dms::Content.for_send(send).text
  end

  test "the intro gate does not hold a no-prize player's other DMs forever" do
    create_intro
    @user.update_columns(prize_key: nil)
    Dms::Intro.offer(@user).update!(status: "sent", sent_at: NOON)
    assert_not Dms::Intro.pending?(@user)
  end

  test "someone who is not onboarded is not offered it" do
    create_intro
    assert_nil Dms::Intro.offer(create_user(onboarded_at: nil, prize_key: "tshirt"))
  end

  test "the intro is not counted in the caps, so the first real DM is not delayed by it" do
    create_intro
    offer(@user)
    DmSend.sole.update!(status: "sent", sent_at: NOON)
    assert offer(@user), "an hour-gap or daily cap would have blocked it if the intro counted"
  end

  test "the seeded intro is off, one variant, Armand's wording and one Unsubscribe action button" do
    seed_intro
    message = DmMessage.find_by!(key: "intro")
    assert_not message.enabled
    assert_equal [ 1, false, 0 ], [ message.max_sends_per_user, message.counts_toward_caps, message.holdout_percent ]
    variant = message.variants.sole
    assert_equal "Hi there, I'll message you here to help you stay on track to get {goal}. If you'd rather I didn't, tap Unsubscribe below.", variant.body
    assert_equal [ { "label" => "Unsubscribe", "kind" => "action", "action_id" => "unsubscribe" } ], variant.buttons
    assert variant.valid?
    seed_intro # twice is harmless
    assert_equal 1, DmMessage.where(key: "intro").count
    assert_equal 1, message.variants.count
  end

  test "the Unsubscribe button is emitted as action dm:intro:unsubscribe with the token in its value" do
    seed_intro
    DmMessage.find_by!(key: "intro").update!(enabled: true)
    send = Dms::Intro.offer(@user)
    content = Dms::Content.for_send(send)
    button = content.blocks.last[:elements].sole
    assert_equal [ "Unsubscribe", "dm:intro:unsubscribe" ], [ button[:text][:text], button[:action_id] ]
    assert_equal send.token, JSON.parse(button[:value])["t"]
  end

  test "muting is one method on the user, stamps the DM it was answered from, and unmuting clears it" do
    create_intro
    send = Dms::Intro.offer(@user)
    @user.mute_dms!(send)
    assert @user.reload.dms_muted?
    assert send.reload.opted_out_at
    stamp = @user.dm_muted_at
    @user.mute_dms!(send)
    assert_equal stamp, @user.reload.dm_muted_at
    @user.unmute_dms!
    assert_not @user.reload.dms_muted?
  end
end
