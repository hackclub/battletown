require "test_helper"
require_relative "../support/dms_helper"

class DmModelsTest < ActiveSupport::TestCase
  include DmsHelper

  test "a new message is off by default, and holds its caps defaults" do
    message = DmMessage.create!(key: "fresh", name: "Fresh", trigger: "after_sync")
    assert_not message.enabled
    assert_equal [ "everyone", 0, 0, nil, true ], [ message.audience, message.holdout_percent, message.cooldown_hours, message.max_sends_per_user, message.counts_toward_caps ]
  end

  test "message validations" do
    assert_not DmMessage.new(key: "Bad Key", name: "x", trigger: "scheduled").valid?
    assert_not DmMessage.new(key: "ok_key", name: "x", trigger: "Not A Trigger").valid?
    assert DmMessage.new(key: "ok_key", name: "x", trigger: "event:ship_approved").valid?
    assert_not DmMessage.new(key: "ok_key", name: "x", trigger: "scheduled", audience: "nobody_knows").valid?
    assert_not DmMessage.new(key: "ok_key", name: "x", trigger: "scheduled", holdout_percent: 101).valid?
    assert_not DmMessage.new(key: "ok_key", name: "x", trigger: "scheduled", preference_kind: "dm").valid?
    assert_not DmMessage.new(key: "ok_key", name: "x", trigger: "scheduled", preference_kind: "made_up").valid?
    assert DmMessage.new(key: "ok_key", name: "x", trigger: "scheduled", preference_kind: "link_question").valid?
    create_dm(key: "taken")
    assert_not DmMessage.new(key: "taken", name: "x", trigger: "scheduled").valid?
  end

  test "the winner must be a variant of the same message" do
    message = create_dm(key: "one")
    other = create_dm(key: "two")
    assert_not message.update(winner_variant: other.variants.first)
    assert message.update(winner_variant: message.variants.first)
  end

  test "variant buttons are checked: shape, kinds, labels, links and unique actions" do
    message = create_dm
    build = ->(buttons) { message.variants.build(label: "v#{rand(1_000_000)}", body: "Hi", buttons: buttons) }
    assert build.call([ DmsHelper::LINK_BUTTON, DmsHelper::ACTION_BUTTON ]).valid?
    assert_not build.call([ { "label" => "x", "kind" => "poke" } ]).valid?
    assert_not build.call([ { "label" => "", "kind" => "link", "url_template" => "https://x.example" } ]).valid?
    assert_not build.call([ { "label" => "x" * 76, "kind" => "link", "url_template" => "https://x.example" } ]).valid?
    assert_not build.call([ { "label" => "x", "kind" => "link", "url_template" => "javascript:alert(1)" } ]).valid?
    assert_not build.call([ { "label" => "x", "kind" => "link", "url_template" => "https://x.example", "style" => "garish" } ]).valid?
    assert_not build.call([ { "label" => "x", "kind" => "action", "action_id" => "Bad Id" } ]).valid?
    assert_not build.call([ { "label" => "x", "kind" => "action", "action_id" => "same" }, { "label" => "y", "kind" => "action", "action_id" => "same" } ]).valid?
    assert_not build.call(Array.new(5) { |i| { "label" => "x", "kind" => "action", "action_id" => "a#{i}" } }).valid?
    assert_not build.call("nope").valid?
  end

  test "variant body, weight and unique label" do
    message = create_dm
    assert_not message.variants.build(label: "x", body: "", weight: 1).valid?
    assert_not message.variants.build(label: "x", body: "a" * 3000).valid?
    assert_not message.variants.build(label: "x", body: "a", weight: 0).valid?
    assert_not message.variants.build(label: "plain", body: "dup").valid?
  end

  test "a variant is renderable only when every variable of its text and buttons has a value" do
    variant = create_dm(variants: [ { label: "v", body: "Hi {name}", buttons: [ DmsHelper::LINK_BUTTON ] } ]).variants.first
    assert_not variant.renderable?({ name: "Sam" })
    assert_not variant.renderable?({ project_id: 1 })
    assert variant.renderable?({ name: "Sam", project_id: 1 })
  end

  test "a send gets a random url-safe token and a person's data goes with them" do
    user = users(:onboarded)
    message = create_dm
    first = DmSend.create!(user: user, dm_message: message, subject_key: "a")
    second = DmSend.create!(user: user, dm_message: message, subject_key: "b")
    assert_match(/\A[A-Za-z0-9_-]{32}\z/, first.token)
    assert_not_equal first.token, second.token
    assert_equal "queued", first.status
    user.destroy!
    assert_equal 0, DmSend.where(id: [ first.id, second.id ]).count
  end

  test "a message that has been offered cannot be deleted, a message with no sends takes its variants with it" do
    used = create_dm(key: "used")
    DmSend.create!(user: users(:onboarded), dm_message: used, subject_key: "a")
    assert_raises(ActiveRecord::InvalidForeignKey) { used.destroy! }
    unused = create_dm(key: "unused")
    unused.destroy!
    assert_equal 0, DmVariant.where(dm_message_id: unused.id).count
  end
end
