require "test_helper"
require_relative "../support/shop_options_helper"

# The choices a goal aims at (users.prize_options): only choices the prize offers now are saved, a new prize starts with none, and a choice staff
# archive later never blocks the person's next save.
class UserPrizeOptionsTest < ActiveSupport::TestCase
  include ShopOptionsHelper

  setup do
    @shop = make_options_shop!
    @user = users(:onboarded)
    @user.update!(prize_key: "tshirt")
  end

  test "choices the prize offers are saved with it, and the goal counts them" do
    with_feature(:shop_options) do
      assert @user.update(prize_key: "tshirt", prize_options: { "colour" => "red", "size" => "l" })
      assert_equal({ "colour" => "red", "size" => "l" }, @user.reload.prize_options)
      assert_equal 65, @user.goal.coins
    end
  end

  test "a choice the prize does not offer, an archived one, a made-up group, a blank pick or a malformed map is refused" do
    @shop.large.update!(active: false)
    with_feature(:shop_options) do
      [ { "colour" => "teal" }, { "size" => "l" }, { "flavour" => "red" }, { "colour" => "" }, { "colour" => [ "red" ] }, { "Colour" => "red" } ].each do |picks|
        @user.reload
        assert_not @user.update(prize_options: picks), picks.inspect
        assert_predicate @user.errors[:prize_options], :present?
      end
      assert_equal({}, @user.reload.prize_options)
    end
  end

  test "choices are refused while the shop_options flag is off (the prize offers none)" do
    without_feature(:shop_options) do
      assert_not @user.update(prize_options: { "colour" => "red" })
    end
  end

  test "a new prize saved without choices starts with none" do
    with_feature(:shop_options) { @user.update!(prize_options: { "colour" => "red" }) }
    @user.update!(prize_key: "keychain")
    assert_equal({}, @user.reload.prize_options)
  end

  # Two items sharing a group and option key: the switch sends the very map the old goal held, so the choices are "unchanged", yet they were sent.
  test "a new prize saved with the same choices the old goal held keeps them" do
    keychain_colour = make_group!("keychain", key: "colour", label: "Colour")
    make_option!(keychain_colour, key: "red", label: "Red", coins_delta: 7)
    Prize.reload!
    with_feature(:shop_options) do
      @user.update!(prize_options: { "colour" => "red" })
      user = User.find(@user.id)
      assert user.update(prize_key: "keychain", prize_options: { "colour" => "red" })
      assert_equal({ "colour" => "red" }, user.reload.prize_options)
      assert_equal Prize.find("keychain").coins + 7, user.goal.coins
      user.update!(prize_key: "tshirt")
      assert_equal({}, user.reload.prize_options, "the next switch that sends none still starts with none")
    end
  end

  test "a choice archived after it was saved never blocks a later save; the goal just stops counting it" do
    with_feature(:shop_options) do
      @user.update!(prize_options: { "colour" => "red" })
      @shop.red.update!(active: false)
      user = User.find(@user.id)
      assert user.update(display_name: "Pat Teen")
      assert_equal({ "colour" => "red" }, user.reload.prize_options)
      assert_equal 50, user.goal.coins
    end
  end

  test "goal follows the prize and the choices in memory, and the saved goal does not" do
    with_feature(:shop_options) do
      @user.prize_options = { "colour" => "red" }
      assert_equal 55, @user.goal.coins
      assert_equal 50, @user.goal_in_database.coins
      @user.prize_options = { "size" => "l" }
      assert_equal 60, @user.goal.coins
      @user.prize_key = nil
      assert_nil @user.goal
    end
  end
end
