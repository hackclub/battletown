require "test_helper"

class NpsStateTest < ActiveSupport::TestCase
  setup { @user = users(:onboarded) }

  test "a new row has zeroed counters and no times" do
    state = NpsState.create!(user: @user)
    assert_equal [ 0, 0 ], [ state.dismissals_in_a_row, state.dms_unanswered_in_a_row ]
    assert_nil state.closed_at
  end

  test "one row per person, and for_user finds or creates it" do
    first = NpsState.for_user(@user)
    assert_equal first, NpsState.for_user(@user)
    assert_equal 1, NpsState.where(user_id: @user.id).count
    assert_raises(ActiveRecord::RecordNotUnique) { NpsState.new(user: @user).save!(validate: false) }
  end

  test "closed_at is the later of the last answer and the last dismissal" do
    t = Time.utc(2026, 11, 12, 12)
    assert_equal t, NpsState.new(last_answered_at: t - 1.day, last_dismissed_at: t).closed_at
    assert_equal t, NpsState.new(last_answered_at: t).closed_at
    assert_equal t, NpsState.new(last_dismissed_at: t).closed_at
  end

  test "the counters cannot be negative, in the model or in the database" do
    assert_not NpsState.new(user: @user, dismissals_in_a_row: -1).valid?
    assert_not NpsState.new(user: @user, dms_unanswered_in_a_row: -1).valid?
    assert_raises(ActiveRecord::StatementInvalid) { NpsState.new(user: @user, dismissals_in_a_row: -1).save!(validate: false) }
  end

  test "it holds instants and counters only: no text, no address, no device, no path" do
    assert_equal %w[created_at dismissals_in_a_row dms_unanswered_in_a_row id last_answered_at last_dismissed_at last_dm_sent_at last_seen_at updated_at user_id],
                 NpsState.column_names.sort
  end

  test "deleting the user deletes the row" do
    NpsState.create!(user: @user)
    assert_difference -> { NpsState.count }, -1 do
      User.where(id: @user.id).delete_all
    end
  end
end
