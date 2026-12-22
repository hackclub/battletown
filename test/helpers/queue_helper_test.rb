require "test_helper"

class QueueHelperTest < ActionView::TestCase
  include AdminHelper

  test "review_duration words a wait in whole units, and a dash for no figure" do
    assert_equal "—", review_duration(nil)
    assert_equal "under an hour", review_duration(59 * 60)
    assert_equal "1 hour", review_duration(3600)
    assert_equal "3 hours", review_duration(3 * 3600)
    assert_equal "1 day", review_duration(86_400)
    assert_equal "2 days", review_duration(2 * 86_400)
  end
end
