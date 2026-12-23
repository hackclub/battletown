require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

# Up and Down on a choice's row (besides its Position box): one place at a time, audited like any other edit of the choice, and refused when the page the
# button was on is out of date. The table is also one card per choice on a phone (data-variant="cards"), so every action is in the markup of each row.
class AdminShopOptionsReorderTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    @admin = users(:onboarded)
    as_admin(@admin)
    @colour = make_group!("tshirt", key: "colour", label: "Colour")
    @black = make_option!(@colour, key: "black", label: "Black", position: 0)
    @red = make_option!(@colour, key: "red", label: "Red", position: 1)
    @blue = make_option!(@colour, key: "blue", label: "Blue", position: 2)
  end

  def page = "/admin/shop/tshirt/options"

  def move_path(option) = "#{page}/groups/#{option.group.key}/options/#{option.key}/move"

  def keys_in_order = @colour.options.reload.map(&:key)

  # What the Up or Down button on the page posts: the row's and its neighbour's lock_versions as of now.
  def button_params(option, direction, neighbour, **overrides)
    { direction: direction, lock_version: option.lock_version, neighbour_key: neighbour.key, neighbour_lock_version: neighbour.lock_version }.merge(overrides)
  end

  test "Up swaps a choice with the one above, Down with the one below, and a row at either end has no button that way" do
    patch move_path(@red), params: button_params(@red, "up", @black)
    assert_response :see_other
    assert_equal %w[red black blue], keys_in_order
    patch move_path(@red), params: button_params(@red.reload, "down", @black.reload)
    assert_equal %w[black red blue], keys_in_order
    get page
    assert_select "#option-colour-black button[aria-label='Move Black up']", 0
    assert_select "#option-colour-black button[aria-label='Move Black down']", 1
    assert_select "#option-colour-blue button[aria-label='Move Blue down']", 0
    assert_select "#option-colour-red button[aria-label='Move Red up']", 1
    assert_select "#option-colour-red button[aria-label='Move Red down']", 1
  end

  test "the Position box still works" do
    patch "#{page}/groups/colour/options/black", params: { shop_option: { position: 3, lock_version: @black.lock_version } }
    assert_equal %w[red blue black], keys_in_order
  end

  test "a move renumbers from 0 in the order shown, so choices that shared a position can still be moved" do
    @black.update!(position: 5)
    @red.update!(position: 5)
    @blue.update!(position: 5)
    patch move_path(@red), params: button_params(@red.reload, "up", @black.reload)
    assert_equal %w[red black blue], keys_in_order
    assert_equal [ 0, 1, 2 ], @colour.options.reload.map(&:position)
  end

  test "a move is audited as an edit of the choice: keys, the field and the places, never a label" do
    assert_difference -> { AdminAuditEvent.where(action: "shop_option_updated").count }, 1 do
      patch move_path(@blue), params: button_params(@blue, "up", @red)
    end
    row = AdminAuditEvent.where(action: "shop_option_updated").order(:id).last
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "colour", "option_key" => "blue", "changed" => "position", "direction" => "up",
                   "position_before" => 2, "position_after" => 1 }, row.metadata)
    assert_empty AdminAudit::Metadata.problems(row.metadata)
  end

  test "a page that is out of date is refused and nothing moves: somebody else moved first" do
    stale = button_params(@blue, "up", @red)
    patch move_path(@red), params: button_params(@red, "up", @black) # another admin
    patch move_path(@blue), params: stale
    assert_response :see_other
    follow_redirect!
    assert_match(/Someone else changed Blue/, CGI.unescapeHTML(response.body))
    assert_equal %w[red black blue], keys_in_order
  end

  test "a wrong neighbour, a stale lock_version or a made-up direction changes nothing and is never a 500" do
    before = @colour.options.reload.map { |option| [ option.key, option.position, option.lock_version ] }
    patch move_path(@red), params: button_params(@red, "up", @blue)
    patch move_path(@red), params: button_params(@red, "up", @black, lock_version: @red.lock_version + 3)
    patch move_path(@red), params: button_params(@red, "up", @black, neighbour_lock_version: "x")
    patch move_path(@red), params: button_params(@red, "sideways", @black)
    patch move_path(@red), params: button_params(@red, "up", @black, lock_version: "")
    patch move_path(@red), params: {}
    patch move_path(@black), params: button_params(@black, "up", @red) # the top row has nothing above it
    assert_equal before, @colour.options.reload.map { |option| [ option.key, option.position, option.lock_version ] }
    assert_equal 0, AdminAuditEvent.where(action: "shop_option_updated").count
  end

  test "two moves at once end in a consistent order: the second, drawn from the same page, is refused" do
    first = button_params(@red, "up", @black)
    second = button_params(@blue, "up", @red)
    patch move_path(@red), params: first
    patch move_path(@blue), params: second
    assert_equal %w[red black blue], keys_in_order
    assert_equal [ 0, 1, 2 ], @colour.options.reload.map(&:position)
  end

  test "an archived choice moves like any other, and only admins may move" do
    @red.update!(active: false)
    patch move_path(@red), params: button_params(@red.reload, "up", @black.reload)
    assert_equal %w[red black blue], keys_in_order
    reset!
    patch move_path(@red), params: button_params(@red, "up", @black)
    assert_response :not_found
  end

  test "the choices table is a card list on a phone: every cell names itself and the actions are in each row" do
    get page
    assert_select "table.admin-options__table[data-variant~=cards]"
    assert_select "#option-colour-red td[data-label='Extra coins']", 1
    assert_select "#option-colour-red td[data-label='Extra cost (USD)']", 1
    assert_select "#option-colour-red td[data-label='Extra coins before the sale']", 1
    assert_select "#option-colour-red td[data-label='Picture']", 1
    assert_select "#option-colour-red td[data-label='Position']", 1
    assert_select "#option-colour-red td[data-label='Used by']", 1
    assert_select "#option-colour-red td.admin-card__action button", minimum: 4 # Save, Up, Down, Archive (and Delete when no order used it)
  end

  test "the add a choice form keeps its hint outside the key field, so the boxes line up" do
    get page
    assert_select "form.admin-options__add .field", 7 # key, name, extra coins, extra cost, coins before the sale, picture, position
    assert_select "form.admin-options__add .field .field__hint", 0
    assert_select "form.admin-options__add p#new-option-colour-key-hint.admin-options__add-hint", 1
    assert_select "input#new-option-colour-key[aria-describedby='new-option-colour-key-hint']"
  end
end
