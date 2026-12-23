require "test_helper"

class Ships::LimitsLapseTest < ActiveSupport::TestCase
  H = 3600

  def limits(**extra) = Ships::Limits.new(coded_seconds: 10 * H, ai_coding_seconds: 0, art_seconds: 4 * H, lapse_seconds: 2 * H, **extra)

  test "Lapse is art by default" do
    limit = limits
    assert_equal [ 4 * H, 2 * H, 0, 0 ], [ limit.art, limit.lapse, limit.lapse_cut, limit.lapse_coding ]
    assert_equal 6 * H, limit.coding
  end

  test "Lapse the reviewer says was coding counts as coded hours, not under the art cap" do
    limit = limits(reviewer_lapse_coding_hours: 1.5)
    assert_equal [ 2.5 * H, 0.5 * H, 6 * H + 1.5 * H ], [ limit.art, limit.lapse, limit.coding ].map(&:to_f)
    assert_operator limit.most, :>, limits.most
  end

  test "Lapse the reviewer does not count is taken off the hours and said in the reason" do
    limit = limits(reviewer_lapse_hours: 0.5)
    assert_equal [ 1.5 * H, 0.5 * H ].map(&:to_f), [ limit.lapse_cut, limit.lapse ].map(&:to_f)
    assert_operator limit.most, :<=, 8.5 * H
    assert_match(/1\.5 h of the 2 h on Lapse was not counted/, limit.reason)
  end
end
