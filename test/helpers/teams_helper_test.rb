require "test_helper"

class TeamsHelperTest < ActionView::TestCase
  # The one "+" takes the next team place (c1 left, c2 right, c3 left, c4 right), unless that side already has more circles than the other: then it takes the place beside it.
  test "the plus stands on the side with fewer circles" do
    assert_equal 1, crew_slot_place(0, 0), "nobody yet: the first place, on the left"
    assert_equal 1, crew_slot_place(0, 2), "two others, one each side: the left is as full as the right, so the first place"
    assert_equal 2, crew_slot_place(0, 3), "three others: the left has one more, so the plus goes right"
    assert_equal 2, crew_slot_place(0, 11), "eleven others: six left, five right, the plus goes right"
    assert_equal 2, crew_slot_place(1, 0), "one teammate on the left: the next place is already the right"
    assert_equal 4, crew_slot_place(2, 3), "two teammates and three others: the left has more, the plus takes the fourth place"
    assert_equal 3, crew_slot_place(2, 2), "level sides: the third place"
  end
end
