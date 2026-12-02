require "test_helper"
require_relative "../support/fighters_helper"

class BossStageChannelTest < ActionCable::Channel::TestCase
  include FightersHelper

  setup do
    @user = users(:onboarded)
    @boss = make_boss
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

  test "it follows the same stream after a boss falls and the next one is live" do
    @boss.update!(ended_at: Time.utc(2026, 11, 15), defeated_at: Time.utc(2026, 11, 15))
    successor = make_boss(spawned_at: Time.utc(2026, 11, 15))
    subscribe
    assert subscription.confirmed?
    assert_has_stream Bosses::Live.stream_for(successor)
  end

  test "it is turned away when there is no live boss to follow" do
    @boss.destroy!
    subscribe
    assert subscription.rejected?
  end
end
