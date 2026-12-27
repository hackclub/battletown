require "test_helper"

class ShopItemsLiveSnapshotTest < ActiveSupport::TestCase
  test "the snapshot's items all have a picture file and a price, and no key repeats" do
    rows = ShopItems::LiveSnapshot.rows
    assert_equal rows.size, rows.map { |row| row[:key] }.uniq.size
    rows.each do |row|
      assert ShopItems::LiveSnapshot::DIRECTORY.join("live_shop_pictures", row[:image]).file?, "#{row[:key]} has no picture file"
      assert_predicate row[:coins], :positive?
    end
  end

  test "loading it sets the live prizes in the live order, archives the placeholders and can run again" do
    placeholder = ShopItem.where(kind: "regular").first
    assert_equal ShopItems::LiveSnapshot.rows.size, ShopItems::LiveSnapshot.call
    assert_equal ShopItems::LiveSnapshot.rows.map { |row| row[:key] }, ShopItem.where(kind: "regular", active: true).order(:position).pluck(:key)
    assert_not placeholder.reload.active
    assert ShopItem.find_by!(key: "framework_grant").image?
    assert_no_difference "ShopItem.count" do
      ShopItems::LiveSnapshot.call
    end
  end
end
