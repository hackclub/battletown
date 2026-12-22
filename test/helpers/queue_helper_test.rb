require "test_helper"

class QueueHelperTest < ActionView::TestCase
  test "review_duration words a wait in whole hours up to two days, then whole days, and a dash for no figure" do
    assert_equal "—", review_duration(nil)
    assert_equal "under an hour", review_duration(59 * 60)
    assert_equal "1 hour", review_duration(3600)
    assert_equal "23 hours", review_duration(23.3 * 3600)
    assert_equal "44 hours", review_duration(44 * 3600)
    assert_equal "2 days", review_duration(2 * 86_400)
    assert_equal "3 days", review_duration(2.6 * 86_400)
  end
end
