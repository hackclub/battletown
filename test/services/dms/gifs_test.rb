require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"
require Rails.root.join("db/migrate/20261209150100_seed_intro_dm")

class Dms::GifsTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper

  POOL = [ { "url" => "https://media.giphy.com/media/a/giphy.gif", "alt" => "A waving cat" },
           { "url" => "https://media.giphy.com/media/b/giphy.gif", "alt" => "A waving dog" } ].freeze

  setup do
    @user = create_user(slack_id: "UGIF000001", onboarded_at: Time.current)
    DmMessage.where(key: "intro").destroy_all
  end

  def queued_send(pool)
    create_dm(variants: [ { label: "plain", body: "Nice work, {name}!", gifs: pool, buttons: [ DmsHelper::ACTION_BUTTON.merge("value_template" => "x") ] } ])
    offer(@user)
  end

  def types(send) = Dms::Content.for_send(send).blocks.map { |block| block[:type] }

  test "with the flag on and a pool: an image block sits between the text and the buttons, and its url is stored on the send" do
    send = queued_send(POOL)
    with_env("DM_GIFS" => "1") do
      assert_equal %w[section image actions], types(send)
      image = Dms::Content.for_send(send).blocks.second
      chosen = POOL.find { |gif| gif["url"] == image[:image_url] }
      assert chosen
      assert_equal chosen["alt"], image[:alt_text]
      assert_equal chosen["url"], send.reload.gif_url
    end
  end

  test "the GIF is picked once: later builds reuse the stored one" do
    send = queued_send(POOL)
    with_env("DM_GIFS" => "1") do
      first = Dms::Content.for_send(send).blocks.second[:image_url]
      10.times { assert_equal first, Dms::Content.for_send(send.reload).blocks.second[:image_url] }
    end
  end

  test "no image block with the flag off, unset, or anything but 1" do
    send = queued_send(POOL)
    [ nil, "0", "true" ].each do |value|
      with_env("DM_GIFS" => value) { assert_equal %w[section actions], types(send) }
    end
    assert_nil send.reload.gif_url
  end

  test "no image block when the variant has no pool, even with the flag on" do
    send = queued_send([])
    with_env("DM_GIFS" => "1") { assert_equal %w[section actions], types(send) }
    assert_nil send.reload.gif_url
  end

  test "a pool entry needs an https url and an alt text" do
    variant = DmMessage.create!(key: "gifcheck", name: "G", trigger: "scheduled").variants.new(label: "a", body: "Hi")
    variant.gifs = [ { "url" => "http://x/y.gif", "alt" => "no tls" } ]
    assert_not variant.valid?
    variant.gifs = [ { "url" => "https://x/y.gif", "alt" => "" } ]
    assert_not variant.valid?
    variant.gifs = POOL
    assert variant.valid?
  end

  test "the library holds Save Point's pools, with the celebration alias shared" do
    assert_equal 9, Dms::Gifs.pool("celebration").size
    assert_equal Dms::Gifs.pool("celebration"), Dms::Gifs.pool("nudge.streak_saver")
    assert_equal 2, Dms::Gifs.pool("nudge.pledge_setup").size
    assert_equal [], Dms::Gifs.pool("no.such.key")
  end

  test "the seeded intro carries the waving pool, which is the library's pledge_setup pool" do
    ActiveRecord::Migration.suppress_messages { SeedIntroDm.new.up }
    variant = DmMessage.find_by!(key: "intro").variants.sole
    assert_equal Dms::Gifs.pool("nudge.pledge_setup"), variant.gifs
  end
end
