require "test_helper"

class AdminWaitingTest < ActiveSupport::TestCase
  test "the total is ships plus requested orders plus merch claims, and a flagged table is not read with its flag off" do
    waiting = AdminWaiting.call
    assert_equal waiting.ships + waiting.orders_requested + waiting.merch_requested.to_i, waiting.total
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] }
    without_feature(:unified_airtable) do
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { assert_nil AdminWaiting.call.unified }
    end
    assert_empty queries.grep(/unified_airtable_pushes/)
  end

  test "merch and survey counts are nil while their flags are off" do
    without_feature(:merch_track) { without_feature(:nps) { waiting = AdminWaiting.call; assert_nil waiting.merch_requested; assert_nil waiting.nps } }
  end
end
