require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/ships_test_support"

# Shop::StickerUnlock: the free sticker is earned by the first 15 minutes of coded time on the player's connected (linked) Hackatime projects,
# counted in Battletown (config/game.yml sticker.unlock_minutes). Players created before sticker.unlock_from keep the instant offer.
class Shop::StickerUnlockTest < ActiveSupport::TestCase
  include BossesHelper
  include ShipsTestSupport

  setup do
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    @cutoff = Time.zone.parse(Shop::StickerUnlock.config.fetch(:unlock_from))
    @user.update_columns(signed_up_on: @today - 30, created_at: @cutoff + 1.day) # a new player: waits for 15 minutes
    make_project(@user) # links the Hackatime project "space-farm"
  end

  test "the threshold and the cutoff are in the game config" do
    assert_equal 15, Rails.application.config_for(:game).fetch(:sticker).fetch(:unlock_minutes)
    assert_equal 900, Shop::StickerUnlock.unlock_seconds
    assert @cutoff.present?
  end

  test "no coded time: not earned, the whole 15 minutes to go" do
    assert_not Shop::StickerUnlock.earned?(@user)
    assert_equal 900, Shop::StickerUnlock.remaining_seconds(@user)
  end

  test "one second short is not earned, and exactly 15 minutes is" do
    code(@user, @today, 899)
    assert_not Shop::StickerUnlock.earned?(@user)
    code(@user, @today, 1)
    assert Shop::StickerUnlock.earned?(@user)
  end

  test "coded time adds up over days, and a negative adjustment on the project takes it back" do
    code(@user, @today - 1, 600)
    code(@user, @today, 400)
    assert Shop::StickerUnlock.earned?(@user)
    HourEntry.create!(user: @user, local_date: @today, seconds: -200, source: "adjustment", note: "test", hackatime_project: "space-farm", idempotency_key: SecureRandom.hex(8))
    assert_not Shop::StickerUnlock.earned?(@user)
  end

  test "only time on a Hackatime project linked to one of the player's projects counts" do
    code(@user, @today, 3600, hackatime: "not-linked")
    add_hours(@user, @today, 3600) # manual time with no Hackatime project
    assert_not Shop::StickerUnlock.earned?(@user)
    code(@user, @today, 900, hackatime: "space-farm")
    assert Shop::StickerUnlock.earned?(@user)
  end

  test "time on someone else's linked project is never counted" do
    other = users(:new_user)
    other.update_columns(signed_up_on: @today - 30)
    make_project(other, hackatime: "theirs")
    code(other, @today, 3600, hackatime: "theirs")
    assert_not Shop::StickerUnlock.earned?(@user)
  end

  test "time before the sign-up date does not count" do
    code(@user, @today - 40, 3600)
    assert_not Shop::StickerUnlock.earned?(@user)
  end

  test "a player created before the cutoff has it at once, one created after waits" do
    @user.update_columns(created_at: @cutoff - 1.second)
    assert Shop::StickerUnlock.grandfathered?(@user)
    assert Shop::StickerUnlock.earned?(@user)
    @user.update_columns(created_at: @cutoff + 1.second)
    assert_not Shop::StickerUnlock.grandfathered?(@user)
    assert_not Shop::StickerUnlock.earned?(@user)
  end
end
