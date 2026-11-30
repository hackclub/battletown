require "test_helper"
require_relative "../support/fighters_helper"

class BossStageChannelTest < ActionCable::Channel::TestCase
  include FightersHelper

  setup do
    @user = users(:onboarded)
    @boss = make_boss(starts_on: friday_on_or_before(Time.current.utc.to_date))
    stub_connection current_user_id: @user.id
  end

  test "an onboarded player follows the one stream of the stage, the same for everybody and for every boss" do
    subscribe
    assert subscription.confirmed?
    assert_has_stream "boss_stage"
    assert_equal "boss_stage", Bosses::Live.stream_for(@boss)
  end

  test "it is turned away while the kill switch is on" do
    with_feature(:live_updates_paused) do
      subscribe
      assert subscription.rejected?
    end
  end

  test "it is turned away when there is no boss to follow" do
    @boss.destroy!
    subscribe
    assert subscription.rejected?
  end
end
