require "test_helper"
require_relative "../../support/shop_helper"

# When the free sticker opens up (Shop::StickerUnlock): 15 counted coded minutes in total since sign-up, the game's own counting.
class Shop::StickerUnlockTest < ActiveSupport::TestCase
  include ShopTestHelper

  SIGNED_UP = Date.new(2026, 11, 1)

  setup do
    @user = build_user(created_on: SIGNED_UP)
  end

  def code(seconds, on: SIGNED_UP + 1, source: "manual", user: @user)
    HourEntry.create!(user: user, local_date: on, seconds: seconds, source: source, note: "t", idempotency_key: SecureRandom.hex(6))
  end

  def unlock(user = @user) = Shop::StickerUnlock.new(user)

  # --- the key in config/game.yml ---

  test "the shipped config says 15 minutes" do
    config = Shop::StickerUnlock::Config.current
    assert_equal 15, config.unlock_minutes
    assert_equal 900, config.unlock_seconds
    assert_equal 15, Rails.application.config_for(:game).fetch(:stickers).fetch(:unlock_minutes)
  end

  test "the config is checked: a whole number of minutes from 1 to 1440, and the key must be there" do
    assert_equal 1, Shop::StickerUnlock::Config.from_hash(unlock_minutes: 1).unlock_minutes
    assert_equal 1440, Shop::StickerUnlock::Config.from_hash(unlock_minutes: "1440").unlock_minutes
    [ 0, -5, 1441, "soon", nil, 1.5 ].each do |bad|
      error = assert_raises(ArgumentError, bad.inspect) { Shop::StickerUnlock::Config.from_hash(unlock_minutes: bad) }
      assert_match(/stickers\.unlock_minutes/, error.message)
    end
    assert_raises(KeyError) { Shop::StickerUnlock::Config.from_hash({}) }
  end

  # --- the rule ---

  test "the unlock rule: locked below 900 seconds, open from exactly 900" do
    [ [ 0, false, 0, 15 ], [ 1, false, 0, 15 ], [ 60, false, 1, 14 ], [ 899, false, 14, 1 ], [ 900, true, 15, 0 ], [ 901, true, 15, 0 ], [ 7_200, true, 15, 0 ] ].each do |seconds, open, done, left|
      user = build_user(created_on: SIGNED_UP)
      code(seconds, user: user) if seconds.positive?
      unlock = unlock(user)
      assert_equal open, unlock.unlocked?, "#{seconds} seconds"
      assert_equal seconds, unlock.coded_seconds
      assert_equal done, unlock.minutes_done, "#{seconds} seconds: minutes done"
      assert_equal left, unlock.minutes_left, "#{seconds} seconds: minutes left"
      assert_equal(open ? :unlocked : :locked, unlock.state, "#{seconds} seconds: state")
    end
  end

  test "time is added up over all days since sign-up, not taken from one day" do
    code(600, on: SIGNED_UP)
    assert_not unlock.unlocked?
    code(299, on: SIGNED_UP + 6)
    assert_equal 899, unlock(@user).coded_seconds
    assert_not unlock(@user).unlocked?
    code(1, on: SIGNED_UP + 30)
    assert_predicate unlock(@user), :unlocked?
  end

  test "days before the sign-up date are not counted, and the one it is signed up on is" do
    code(900, on: SIGNED_UP - 1)
    assert_equal 0, unlock.coded_seconds, "hours before sign-up stay in the ledger but count for nothing"
    assert_not unlock.unlocked?
    code(900, on: SIGNED_UP)
    assert_predicate unlock(@user), :unlocked?
  end

  test "a day's adjustments are netted and never below zero, so a correction can take the unlock away" do
    code(900, on: SIGNED_UP + 1)
    assert_predicate unlock, :unlocked?
    code(-100, on: SIGNED_UP + 1, source: "adjustment")
    assert_equal 800, unlock(@user).coded_seconds
    assert_not unlock(@user).unlocked?
    code(-5_000, on: SIGNED_UP + 2, source: "adjustment") # a day cannot go below zero, so it never eats into another day
    assert_equal 800, unlock(@user).coded_seconds
  end

  test "the same time on another person does not count" do
    code(900, user: build_user(created_on: SIGNED_UP))
    assert_not unlock.unlocked?
  end

  # --- claimed, and nothing to offer ---

  test "someone who claimed it is :claimed whatever they have coded, and has nothing to show" do
    code(900)
    Shop::ClaimSticker.call(user: @user)
    assert_equal :claimed, unlock(@user).state
    assert_nil unlock(@user).live_payload
  end

  test "with the sticker archived there is nothing on offer" do
    ShopItem.find_by!(key: "signup_sticker").update!(active: false)
    code(900)
    assert_equal :none, unlock.state
    assert_nil unlock.live_payload
  end

  # --- the sentences and the live payload ---

  test "the message says how long is left, in whole minutes rounded up" do
    assert_equal "Code for 15 minutes to unlock your free sticker. 15 minutes to go.", unlock.message
    code(840)
    assert_equal "Code for 15 minutes to unlock your free sticker. 1 minute to go.", unlock(@user).message
    code(1)
    assert_equal "Code for 15 minutes to unlock your free sticker. 1 minute to go.", unlock(@user).message, "14 minutes 1 second is still 1 minute to go"
  end

  test "require_unlocked! raises Shop::StickerLocked with that message, and is silent once open" do
    error = assert_raises(Shop::StickerLocked) { unlock.require_unlocked! }
    assert_equal unlock.message, error.message
    code(900)
    assert_nil unlock(@user).require_unlocked!
  end

  test "the live payload is the bar's numbers and words, locked or open" do
    code(420)
    assert_equal({ unlocked: false, minutes: 7, target: 15, text: "7 of 15 min", label: "7 of 15 minutes" }, unlock(@user).live_payload)
    code(480)
    assert_equal({ unlocked: true, minutes: 15, target: 15, text: "15 of 15 min", label: "15 of 15 minutes" }, unlock(@user).live_payload)
  end

  test "a different target changes everything that follows from it" do
    config = Shop::StickerUnlock::Config.from_hash(unlock_minutes: 30)
    unlock = Shop::StickerUnlock.new(@user, config: config)
    code(900)
    assert_not unlock.unlocked?
    assert_equal 15, unlock.minutes_left
    assert_equal "7 of 30 min".sub("7", "15"), unlock.progress_text
  end
end
