require "test_helper"

# Staff enter what an item costs Hack Club per region, the countries it ships to and its tier, and can apply the suggested price
# (Admin::ShopItemCostsController). Players never see any of it.
class AdminShopItemCostsTest < ActionDispatch::IntegrationTest
  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @admin = users(:onboarded)
    @item = ShopItem.create!(key: "aula_f75", name: "AULA F75", coins: 400, tier: "shop", kind: "regular")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def admin!
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    sign_in_as @admin
  end

  AULA = { "US" => "79.99", "CA" => "79.99", "UK" => "84.99", "EU" => "$84.99", "AU" => "79.99", "IN" => "87.99", "ROW" => "79.99" }.freeze

  def save(dollars = AULA, ships_to: "US CA GB DE IN", higher_value: "0", store: "aulagear.com", blocked: "br")
    patch "/admin/shop/#{@item.key}/costs", params: {
      costs: dollars.to_h { |region, amount| [ region, { dollars: amount, store: store, note: "" } ] },
      shop_item: { ships_to_text: ships_to, blocked_countries_text: blocked, higher_value: higher_value }
    }
  end

  test "someone who is not staff gets the same 404 as an unknown page, and nothing is saved" do
    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    sign_in_as @admin
    save
    assert_response :not_found
    patch "/admin/shop/#{@item.key}/price", params: { expected: 210 }
    assert_response :not_found
    assert_empty @item.costs.reload
    assert_equal 400, @item.reload.coins
  end

  test "saving the costs stores one row per region in cents, the countries and the tier, with one audit row" do
    admin!
    save
    assert_redirected_to "/admin/shop/aula_f75/edit#costs-heading"
    assert_equal({ "AU" => 7999, "CA" => 7999, "EU" => 8499, "IN" => 8799, "ROW" => 7999, "UK" => 8499, "US" => 7999 }, @item.costs.reload.to_h { |cost| [ cost.region, cost.cost_cents ] })
    assert_equal %w[CA DE GB IN US], @item.reload.ships_to
    assert_equal %w[BR], @item.blocked_countries
    event = AdminAuditEvent.where(action: "shop_item_costs_updated").sole
    assert_equal({ "regions" => "US CA UK EU AU IN ROW", "blend_before_cents" => nil, "blend_after_cents" => 8381, "ships_to_changed" => true, "blocked_changed" => true, "higher_value" => false }, event.metadata)

    get "/admin/shop/aula_f75/edit"
    assert_select "#costs-heading"
    assert_match "$83.81", response.body
    assert_match "210 coins", response.body
    assert_select "input#cost-IN-dollars[value=?]", "87.99"
  end

  test "an empty cost removes that region, and the blend says it rests on fewer regions" do
    admin!
    save
    save(AULA.merge("ROW" => ""))
    assert_equal %w[AU CA EU IN UK US], @item.costs.reload.map(&:region).sort
    get "/admin/shop/aula_f75/edit"
    assert_match "6 of 7 regions", response.body
    assert_equal "ROW", AdminAuditEvent.where(action: "shop_item_costs_updated").last.metadata["regions"]
  end

  test "a cost that is not a dollar amount saves nothing at all" do
    admin!
    save(AULA.merge("IN" => "about 88"), ships_to: "US")
    assert_redirected_to "/admin/shop/aula_f75/edit#costs-heading"
    follow_redirect!
    assert_match "The IN cost must be a dollar amount", response.body
    assert_empty @item.costs.reload
    assert_nil @item.reload.ships_to
    assert_equal 0, AdminAuditEvent.where(action: "shop_item_costs_updated").count
  end

  test "a refused save shows again what was typed" do
    admin!
    save(AULA.merge("IN" => "about 88", "UK" => "70"), ships_to: "US", higher_value: "1", store: "shop.example")
    follow_redirect!
    assert_select "input#cost-IN-dollars[value=?]", "about 88"
    assert_select "input#cost-UK-dollars[value=?]", "70"
    assert_select "input#cost-US-store[value=?]", "shop.example"
    assert_select "input#shop_item_blocked_countries_text[value=?]", "br"
  end

  test "a refused save with a very long paste still comes back with the alert, not a 500" do
    admin!
    long = "9" * 5000
    save(AULA.merge("IN" => long, "UK" => long), ships_to: long, store: long, blocked: long)
    assert_response :see_other
    follow_redirect!
    assert_response :success
    assert_select "[role=alert], .flash, .alert", text: /The costs were not saved/
  end

  test "a refused save with a multibyte paste in every field still comes back with the alert, not a 500" do
    admin!
    emoji = "\u{1F600}" * 5000
    save(AULA.merge("IN" => emoji, "UK" => emoji), ships_to: emoji, store: emoji, blocked: emoji, higher_value: emoji)
    assert_response :see_other
    follow_redirect!
    assert_response :success
    assert_select "[role=alert], .flash, .alert", text: /The costs were not saved/
  end

  test "an unknown country code saves nothing" do
    admin!
    save(ships_to: "US ZZ")
    assert_empty @item.costs.reload
    assert_nil @item.reload.ships_to
  end

  test "a field the form did not send is left as it is" do
    admin!
    save(higher_value: "1")
    patch "/admin/shop/#{@item.key}/costs", params: { costs: { "US" => { dollars: "75" } } }
    assert @item.reload.higher_value
    assert_equal %w[CA DE GB IN US], @item.ships_to
    assert_equal 7500, @item.costs.find_by!(region: "US").cost_cents
  end

  test "saving the same values again writes no audit row" do
    admin!
    save
    save
    assert_equal 1, AdminAuditEvent.where(action: "shop_item_costs_updated").count
  end

  test "using the suggested price sets the coins and records the change; a stale suggestion changes nothing" do
    admin!
    save
    patch "/admin/shop/aula_f75/price", params: { expected: 209 }
    assert_equal 400, @item.reload.coins, "the page showed a suggestion that is no longer right"

    patch "/admin/shop/aula_f75/price", params: { expected: 210 }
    assert_equal 210, @item.reload.coins
    event = AdminAuditEvent.where(action: "shop_item_price_applied").sole
    assert_equal({ "coins_before" => 400, "coins_after" => 210 }, event.metadata)
  end

  test "ticking higher value prices the suggestion at $5 an hour" do
    admin!
    save(higher_value: "1")
    get "/admin/shop/aula_f75/edit"
    assert_match "168 coins", response.body, "$83.81 at $5 an hour, rounded up"
    assert_match "consider unticking higher value", response.body
  end

  test "the list shows the blended cost and what an hour is worth at today's price" do
    admin!
    save
    get "/admin/shop"
    assert_select "#item-aula_f75", text: /\$83\.81/
    assert_select "#item-aula_f75", text: /\$2\.10/
  end
end
