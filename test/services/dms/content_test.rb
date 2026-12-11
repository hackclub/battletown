require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"

# What an engine DM sends (Dms::Content) when its variant is pasted Block Kit: the blocks filled in and wired, pacing's lines around them, then the variant's
# GIF and buttons as before.
class Dms::ContentTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper

  GIF = { "url" => "https://media.giphy.com/media/a/giphy.gif", "alt" => "A waving cat" }.freeze
  BLOCKS = [
    { "type" => "header", "text" => { "type" => "plain_text", "text" => "Hi {name}" } },
    { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "Look" },
      "accessory" => { "type" => "button", "text" => { "type" => "plain_text", "text" => "Open" }, "url" => "https://x.example/{name}" } },
    { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "Pic" }, "accessory" => { "type" => "image", "image_url" => "https://x.example/a.png", "alt_text" => "a" } },
    { "type" => "actions", "elements" => [ { "type" => "button", "text" => { "type" => "plain_text", "text" => "Keep them" }, "action_id" => "keep_alerts" } ] }
  ].freeze

  setup do
    @user = create_user(slack_id: "UCONTENT01", onboarded_at: Time.current)
    DmMessage.where(key: "intro").destroy_all
  end

  def block_send(**variant)
    create_dm(variants: [ { label: "kit", body: "Hi {name}", blocks: BLOCKS, buttons: [ DmsHelper::LINK_BUTTON, { "label" => "Later", "kind" => "action", "action_id" => "later" } ] }.merge(variant) ])
    offer(@user, buttons_vars: { project_id: "7" })
  end

  test "a Block Kit variant sends its blocks filled in and wired, then the GIF and the variant's buttons at their usual positions" do
    send = block_send(gifs: [ GIF ])
    content = with_env("DM_GIFS" => "1") { Dms::Content.for_send(send) }
    assert_equal "Hi Sam", content.text, "the text is still the notification text"
    assert_equal %w[header section section actions image actions], content.blocks.map { |block| block[:type] }
    assert_equal "Hi Sam", content.blocks[0][:text][:text]
    assert_equal [ Notifications::Links.dm_block_click(send.token, 0), "dm:cheer:blink0" ], content.blocks[1][:accessory].values_at(:url, :action_id)
    assert_equal "dm:cheer:keep_alerts", content.blocks[3][:elements].sole[:action_id]
    own = content.blocks.last[:elements]
    assert_equal [ Notifications::Links.dm_click(send.token, 0), "dm:cheer:later" ], [ own[0][:url], own[1][:action_id] ]
  end

  test "pacing's lead goes above the blocks and the tail and the offer line below, as sections" do
    send = block_send
    send.update!(vars: send.vars.merge("_lead" => "Also: 5h tonight", "_tail" => "Streak: 4 days", "_offer" => true))
    blocks = Dms::Content.for_send(send).blocks
    assert_equal({ type: "section", text: { type: "mrkdwn", text: "Also: 5h tonight" } }, blocks.first)
    tail = blocks[BLOCKS.size + 1]
    assert_equal "Streak: 4 days\n#{Dms::Pacing::Extras::OFFER_LINE}", tail[:text][:text]
    assert_includes blocks.last[:elements].map { |button| button[:action_id] }, "dm:cheer:critical_only"
    assert_equal "Also: 5h tonight\nHi Sam\nStreak: 4 days\n#{Dms::Pacing::Extras::OFFER_LINE}", Dms::Content.for_send(send).text
  end

  test "still is the message's own words: no actions, no button accessory, the picture kept" do
    send = block_send(gifs: [ GIF ])
    still = with_env("DM_GIFS" => "1") { Dms::Content.for_send(send).still }
    assert_equal %w[header section section], still.map { |block| block[:type] }
    assert_not still[1].key?(:accessory)
    assert_equal "image", still[2][:accessory][:type]
  end

  test "a text variant's still is its one section" do
    create_dm
    content = Dms::Content.for_send(offer(@user))
    assert_equal [ content.blocks.first ], content.still
  end

  test "the k-th url button redirects to its filled-in address; anything else is nil" do
    send = block_send
    assert_equal "https://x.example/Sam", Dms::Content.block_link_target(send, 0)
    assert_nil Dms::Content.block_link_target(send, 1)
    assert_nil Dms::Content.block_link_target(send, -1)
    assert_nil Dms::Content.block_link_target(send, nil)
    send.dm_variant.update_columns(blocks: [ { "type" => "actions", "elements" => [ { "type" => "button", "text" => { "type" => "plain_text", "text" => "x" }, "url" => "javascript:alert(1)" } ] } ])
    assert_nil Dms::Content.block_link_target(send.reload, 0)
  end

  test "nothing is sent when the blocks name a variable with no value" do
    send = block_send
    send.dm_variant.update_columns(blocks: [ { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "{prize}" } } ])
    assert_nil Dms::Content.for_send(send.reload)
  end
end
