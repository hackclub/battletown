require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_options_helper"

# The queue search finds an order by the combination of choices the way staff read it ("Black / L") and by two choices typed together, in one query
# however many words (Orders::Search).
class AdminOrdersSearchChoicesTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include ShopOptionsHelper
  include AdminSignIn

  setup do
    setup_orders_world(coins: 5000)
    @shop = make_options_shop!
    @xl = make_option!(@shop.size, key: "xl", label: "XL", position: 3)
    @xxl = make_option!(@shop.size, key: "xxl", label: "XXL", position: 4)
    Flipper.enable(:shop_options)
    @black_m = place("colour" => "black", "size" => "m")
    @black_l = place("colour" => "black", "size" => "l")
    @black_xl = place("colour" => "black", "size" => "xl")
    @red_xl = place("colour" => "red", "size" => "xl")
    @red_xxl = place("colour" => "red", "size" => "xxl")
    @plain = place({})
    as_admin(@staff)
  end

  teardown { teardown_orders_world }

  def place(picks) = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: picks)

  def listed(q)
    get admin_orders_path(q: q)
    css_select("tbody tr").map { |row| row["id"].delete_prefix("order-").to_i }.sort
  end

  def ids(*orders) = orders.map(&:id).sort

  # The label is the contract of the box: it names what Orders::Search matches, and not a person (no buyer name, email or Slack id is searched).
  test "the search box is labelled with what it searches" do
    get admin_orders_path
    assert_select "label[for=q]", text: "Item, order number or choices (for example Black / XL)"
    assert_select "label[for=q]", text: /Search item name, choice/, count: 0
  end

  test "a combination as the queue shows it finds that order and no other" do
    assert_equal ids(@black_xl), listed("Black / XL")
    assert_equal ids(@red_xl), listed("Red / XL")
    assert_equal ids(@black_m), listed("Black / M")
  end

  test "two choices typed together in any case and order find the order that holds both" do
    assert_equal ids(@black_xl), listed("black xl")
    assert_equal ids(@black_xl), listed("XL BLACK")
    assert_equal ids(@black_l), listed("black, l")
    assert_equal ids(@black_xl, @red_xl), listed("xl colour")
  end

  test "a word is the start of a choice, so a short size does not match a colour or the group it belongs to" do
    assert_equal ids(@black_l), listed("black l"), "'l' must not match Black, Colour or XL"
    assert_equal ids(@black_m), listed("black m")
    assert_equal ids(@black_xl, @red_xl), listed("xl"), "XL is not found inside XXL"
    assert_equal ids(@black_xl, @red_xl, @red_xxl, @black_m, @black_l).sort, listed("size"), "a group is found by its whole name"
  end

  test "a short word must start a word of the item's name, so a size is not found inside the name of the item" do
    Order.where(id: [ @black_m, @black_l, @black_xl, @red_xl, @red_xxl, @plain ].map(&:id)).update_all(prize_name: "Battletown Club T-shirt")
    assert_equal ids(@black_l), listed("black l"), "'l' sits inside Battletown and Club, which every one of these orders is named"
    assert_equal ids(@black_xl, @red_xl), listed("xl")
    assert_equal ids(@black_m, @black_l, @black_xl, @red_xl, @red_xxl, @plain), listed("club"), "a word that starts a word of the name finds the item"
    assert_equal ids(@black_m, @black_l, @black_xl, @red_xl, @red_xxl, @plain), listed("shirt"), "after a hyphen counts as the start of a word"
    assert_equal ids(@black_m, @black_l, @black_xl, @red_xl, @red_xxl, @plain), listed("ttleto"), "from three letters a word is found anywhere in the name, as it always was"
    assert_empty listed("tl"), "two letters in the middle of the name are not a word"
  end

  test "a label with a slash or a hyphen in it is found by its parts or as typed" do
    @shop.size.options.create!(key: "s_m", label: "S/M", position: 5)
    @shop.colour.options.create!(key: "light_blue", label: "Light-blue", position: 5)
    both = place("colour" => "light_blue", "size" => "s_m")
    assert_equal ids(both), listed("S/M")
    assert_equal ids(both), listed("light-blue s/m")
    assert_equal ids(both), listed("blue m"), "a word after the slash or the hyphen starts a word of the label"
    assert_empty listed("s/xl"), "S/M is not S, XL"
  end

  test "every word must match: one that matches nothing, or the wrong combination, finds nothing" do
    assert_empty listed("black xxl")
    assert_empty listed("black xl purple")
    assert_empty listed("red m")
  end

  test "a word may be the item's name, together with a choice" do
    assert_equal ids(@black_xl), listed("#{@black_xl.prize_name} black xl")
    assert_empty listed("nonexistent-item black")
  end

  test "an order that changed is found by what it holds now" do
    Orders::ChangeOptions.call(order: @black_m, by: @staff, as: :staff, options: { "size" => "xl" }, expected_revision: 0)
    assert_equal ids(@black_m, @black_xl), listed("black xl")
    assert_empty listed("black m")
  end

  test "% and _ in the box are plain characters, whatever the number of words" do
    assert_empty listed("%")
    assert_empty listed("_")
    assert_empty listed("black %")
    assert_empty listed("bl_ck xl")
    assert_empty listed("\\")
  end

  test "only separators finds nothing, and a long string of words is bounded" do
    assert_empty listed("/")
    assert_empty listed(" , / ")
    assert_equal ids(@black_xl), listed("black xl #{'b ' * 20}"), "words past the limit are ignored, and the rest still narrow the list"
  end

  test "an order number still works alone and the number of queries does not grow with the words" do
    # The placeholder item is named "8BitDo Pro 2", so an order whose id is 8 or 2 would also match every order by the item's name (a bare number is
    # an order number AND a word of the text, by design). Name the item without digits so the id is the only thing a number can match.
    Order.where(id: [ @black_m, @black_l, @black_xl, @red_xl, @red_xxl, @plain ].map(&:id)).update_all(prize_name: "Battletown Club T-shirt")
    assert_equal ids(@red_xl), listed("##{@red_xl.id}")
    assert_equal ids(@red_xl), listed(@red_xl.id.to_s)
    count = lambda do |q|
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get admin_orders_path(q: q) }
      queries
    end
    assert_operator count.call("black xl red colour size t"), :<=, count.call("black"), "one query for the list however many words the box has"
  end
end
