require "test_helper"
require_relative "../../support/bosses_helper"

# Shop::StickerUnlock: the free sticker is earned by the first 15 minutes of coded time counted in Battletown (config/game.yml sticker.unlock_minutes).
class Shop::StickerUnlockTest < ActiveSupport::TestCase
  include BossesHelper

  setup do
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    @user.update_columns(signed_up_on: @today - 30)
  end

  test "the threshold is in the game config, 15 minutes" do
    assert_equal 15, Rails.application.config_for(:game).fetch(:sticker).fetch(:unlock_minutes)
    assert_equal 900, Shop::StickerUnlock.unlock_seconds
  end

  test "no coded time: not earned, the whole 15 minutes to go" do
    assert_not Shop::StickerUnlock.earned?(@user)
    assert_equal 900, Shop::StickerUnlock.remaining_seconds(@user)
    assert_equal 15, Shop::StickerUnlock.remaining_minutes(@user)
  end

  test "one second short is not earned, and exactly 15 minutes is" do
    add_hours(@user, @today, 899)
    assert_not Shop::StickerUnlock.earned?(@user)
    assert_equal 1, Shop::StickerUnlock.remaining_minutes(@user)
    add_hours(@user, @today, 1)
    assert Shop::StickerUnlock.earned?(@user)
    assert_equal 0, Shop::StickerUnlock.remaining_minutes(@user)
  end

  test "coded time adds up over days, and a negative adjustment takes it back" do
    add_hours(@user, @today - 1, 600)
    add_hours(@user, @today, 400)
    assert Shop::StickerUnlock.earned?(@user)
    add_hours(@user, @today, -200, source: "adjustment")
    assert_not Shop::StickerUnlock.earned?(@user)
  end

  test "time before the sign-up date does not count" do
    add_hours(@user, @today - 40, 3600)
    assert_not Shop::StickerUnlock.earned?(@user)
  end

  test "another player's time is never counted" do
    add_hours(users(:new_user), @today, 3600)
    assert_not Shop::StickerUnlock.earned?(@user)
  end
end
