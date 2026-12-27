require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"

# The staff editor for an item's option groups and choices (/admin/shop/:key/options): add, rename, reorder, mark required, set the extra
# coins, archive, restore and (only when no order ever used one) delete. Plans: plans/shop-options.md, section 7.
class AdminShopOptionsTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShopTestHelper
  include ShopOptionsHelper

  setup do
    @admin = users(:onboarded)
    @buyer = verified!(users(:new_user))
    give_coins(@buyer, 5000)
    as_admin(@admin)
  end

  def page = "/admin/shop/tshirt/options"

  def groups_path(key = nil) = "#{page}/groups#{"/#{key}" if key}"

  def options_path(group, key = nil) = "#{groups_path(group)}/options#{"/#{key}" if key}"

  def audit_rows(action = nil) = AdminAuditEvent.where(action ? { action: action } : {}).order(:id)

  def used!(option, group: option.group)
    order = Order.create!(user: @buyer, prize_key: "tshirt", prize_name: "T-shirt", coins: 50, base_coins: 50, kind: "purchase", idempotency_key: SecureRandom.hex(8))
    select!(order, option)
    order
  end

  # --- who may open it ---

  test "signed-out visitors and non-admins get a 404 on every options route, and nothing changes" do
    shop = make_options_shop!
    calls = [ [ :get, page ], [ :post, groups_path ], [ :patch, groups_path("colour") ], [ :delete, groups_path("colour") ], [ :patch, "#{groups_path('colour')}/archive" ],
              [ :patch, "#{groups_path('colour')}/restore" ], [ :post, options_path("colour") ], [ :patch, options_path("colour", "black") ],
              [ :delete, options_path("colour", "black") ], [ :patch, "#{options_path('colour', 'black')}/archive" ], [ :patch, "#{options_path('colour', 'black')}/restore" ] ]
    reset!
    [ nil, @buyer ].each do |visitor|
      sign_in_as visitor if visitor
      calls.each do |verb, path|
        public_send(verb, path, params: { shop_option_group: { key: "x", label: "X" }, shop_option: { key: "x", label: "X" } })
        assert_response :not_found, "#{verb} #{path} for #{visitor ? 'a buyer' : 'a visitor'}"
      end
    end
    assert_equal [ "Colour", "Size" ], ShopOptionGroup.in_order.pluck(:label)
    assert_equal 5, shop.red.reload.coins_delta
    assert_equal 0, audit_rows.where("action LIKE 'shop_option%'").count
  end

  # --- the page ---

  test "the page lists every group and choice with a labelled field for each, in an admin tool, never cached" do
    make_options_shop!
    get page
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select ".admin-only"
    assert_select "h1", text: /Options for/
    assert_select "section#group-colour h2", text: /Colour/
    assert_select "section#group-colour .badge", text: "Optional"
    assert_select "section#group-size table tbody tr", 3
    # one header row, and every field of a row has a label (visually hidden) and belongs to that row's own form
    assert_select "label[for=option-colour-red-delta]", text: /Extra coins for Red/
    assert_select "input#option-colour-red-delta[form=option-colour-red-form][value='5'][min='0']"
    assert_select "form#option-colour-red-form input[name='shop_option[label]'][value=Red]"
    assert_select "form#option-colour-red-form input[name=lock_version], form#option-colour-red-form input[name='shop_option[lock_version]']"
    assert_select "button[form=option-colour-red-form]", text: "Save"
    assert_select "table[aria-labelledby=group-colour-choices]"
    assert_select "#add-group-title"
    assert_select "#new-option-colour-title"
  end

  test "ids are unique and every field on the page has a label" do
    shop = make_options_shop!
    shop.size.update!(active: false)
    shop.red.update!(active: false)
    used!(shop.black)
    get page
    ids = css_select("[id]").map { |node| node["id"] }
    assert_equal ids.uniq, ids, "duplicate ids: #{ids.tally.select { |_, count| count > 1 }.keys}"
    css_select("input:not([type=hidden]):not([type=submit]), select, textarea").each do |field|
      labelled = field["aria-label"].present? || field.ancestors("label").any? || css_select("label[for='#{field['id']}']").any?
      assert labelled, "no label for #{field.to_s[0, 120]}"
    end
    css_select("[aria-describedby]").each { |node| assert_select "##{node['aria-describedby']}", 1 }
  end

  test "an option that no order used shows Delete and 'No orders'; a used one shows how many orders and no Delete" do
    shop = make_options_shop!
    2.times { used!(shop.red) }
    get page
    assert_select "tr#option-colour-red td", text: /2 orders/
    assert_select "tr#option-colour-red input[value=Delete]", 0
    assert_select "tr#option-colour-red button", text: "Delete", count: 0
    assert_select "tr#option-colour-black td", text: /No orders/
    assert_select "tr#option-colour-black button", text: "Delete"
    assert_select "section#group-colour p", text: /Used by 2 orders/
    assert_select "section#group-colour button", text: "Delete group", count: 0
    assert_select "section#group-size button", text: "Delete group"
  end

  test "archived groups are under their own heading, archived choices carry the word Archived and a Restore button" do
    shop = make_options_shop!
    shop.size.update!(active: false)
    shop.red.update!(active: false)
    get page
    assert_select ".admin-options__archived details summary", text: /Archived groups \(1\)/
    assert_select "details section#group-size .badge", text: "Archived"
    assert_select "details section#group-size button", text: "Restore group"
    assert_select "tr#option-colour-red .badge", text: "Archived"
    assert_select "tr#option-colour-red button", text: "Restore"
  end

  test "warnings: the flag is off, and a required group with no active choice says players won't be asked" do
    group = make_group!("tshirt", key: "colour", label: "Colour", required: true)
    make_option!(group, key: "black", active: false)
    get page
    assert_select "p.alert[role=status]", text: /shop_options.*flag/
    assert_select "section#group-colour p.alert", text: /required but has no active choices/
    with_feature(:shop_options) do
      get page
      assert_select "p.alert", text: /shop_options/, count: 0
    end
  end

  test "the free sticker has no options page" do
    sticker = ShopItem.find_by!(kind: "free_signup")
    get "/admin/shop/#{sticker.key}/options"
    assert_redirected_to "/admin/shop/#{sticker.key}/edit"
    assert_match(/no options/, flash[:alert])
    post "/admin/shop/#{sticker.key}/options/groups", params: { shop_option_group: { key: "size", label: "Size" } }
    assert_equal 0, ShopOptionGroup.count
    get "/admin/shop/nope/options"
    assert_response :not_found
  end

  test "the item's edit page and the list link to the options, with counts only" do
    shop = make_options_shop!
    used!(shop.red)
    get "/admin/shop/tshirt/edit"
    assert_select "a[href='#{page}']", text: /Edit the options/
    assert_select ".admin-shop-options-link", text: /2 groups, 5 choices, 1 order with choices/
    get "/admin/shop"
    assert_select "tr#item-tshirt .badge", text: "Options"
    assert_select "tr#item-tshirt a[href='#{page}']", text: "Options"
    assert_select "tr#item-custom_sticker .badge", text: "Options", count: 0
  end

  # --- groups ---

  test "adding a group writes it, goes last by default, and writes one audit row with keys and no label" do
    make_options_shop!
    post groups_path, params: { shop_option_group: { key: "material", label: "Pat Teen's material", required: "1" } }
    assert_redirected_to "#{page}#group-material"
    group = ShopOptionGroup.find_by!(key: "material")
    assert_equal [ "Pat Teen's material", true, 2 ], [ group.label, group.required, group.position ]
    row = audit_rows("shop_option_group_created").sole
    assert_equal [ @admin.id, "ShopOptionGroup", group.id ], [ row.actor_id, row.subject_type, row.subject_id ]
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "material", "required" => true }, row.metadata)
    assert_not_includes row.metadata.to_json, "Pat Teen"
  end

  test "a refused group shows why, keeps what was typed and writes nothing" do
    make_options_shop!
    post groups_path, params: { shop_option_group: { key: "Bad Key!", label: "" } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /Key can only use lowercase/
    assert_select ".error-summary li", text: /Label can't be blank/
    assert_select "#new-group-key[value='Bad Key!']"
    post groups_path, params: { shop_option_group: { key: "colour", label: "Another" } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /already used by another group/
    post groups_path, params: { shop_option_group: { key: "other", label: "colour" } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /Label is already used/
    assert_equal 2, ShopOptionGroup.count
    assert_equal 0, audit_rows("shop_option_group_created").count
  end

  test "a refused group rename keeps the typed name in that group's form, and the stored name in its heading" do
    group = make_group!("tshirt", key: "colour", label: "Colour")
    patch groups_path("colour"), params: { shop_option_group: { label: "", position: "7", lock_version: group.lock_version } }
    assert_response :unprocessable_content
    assert_select "#group-colour-title", /Colour/
    assert_select "#group-colour input[name='shop_option_group[position]'][value='7']"
    assert_equal "Colour", group.reload.label
  end

  test "an item holds at most six groups, archived ones included" do
    6.times { |index| make_group!("tshirt", key: "g#{index}", active: index.zero?) }
    get page
    assert_select "#add-group-title ~ p", text: /at most 6 groups/
    assert_select "#new-group-key", 0
    post groups_path, params: { shop_option_group: { key: "seventh", label: "Seventh" } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /at most 6 groups/
    assert_equal 6, ShopOptionGroup.count
  end

  test "renaming a group, marking it required and moving it saves, audits the field names and not the new words" do
    group = make_group!("tshirt", key: "colour", label: "Colour")
    patch groups_path("colour"), params: { shop_option_group: { label: "Shade", required: "1", position: "4", lock_version: group.lock_version } }
    assert_redirected_to "#{page}#group-colour"
    assert_equal [ "Shade", true, 4 ], group.reload.then { |saved| [ saved.label, saved.required, saved.position ] }
    row = audit_rows("shop_option_group_updated").sole
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "colour", "changed" => "label position required" }, row.metadata)
    assert_not_includes row.metadata.to_json, "Shade"
    # saving again with nothing changed writes nothing more
    patch groups_path("colour"), params: { shop_option_group: { label: "Shade", required: "1", position: "4", lock_version: group.reload.lock_version } }
    assert_match(/Nothing to change/, flash[:notice])
    assert_equal 1, audit_rows("shop_option_group_updated").count
  end

  test "a stale form is refused with the item page's wording, and a hostile lock_version is no 500" do
    group = make_group!("tshirt", key: "colour", label: "Colour")
    stale = group.lock_version
    patch groups_path("colour"), params: { shop_option_group: { label: "First", lock_version: stale } }
    patch groups_path("colour"), params: { shop_option_group: { label: "Second", lock_version: stale } }
    assert_redirected_to page
    assert_match(/Someone else changed First while you were editing/, flash[:alert])
    assert_equal "First", group.reload.label
    patch groups_path("colour"), params: { shop_option_group: { label: "Third", lock_version: "99999999999999999999" } }
    assert_response :see_other
    assert_match(/Someone else changed/, flash[:alert])
    assert_equal "First", group.reload.label
    assert_equal 1, audit_rows("shop_option_group_updated").count
  end

  test "bad shapes and numbers are a message, never a 500" do
    make_group!("tshirt", key: "colour", label: "Colour")
    patch groups_path("colour"), params: { shop_option_group: "oops" }
    assert_redirected_to page
    assert_match(/incomplete/, flash[:alert])
    patch groups_path("colour"), params: {}
    assert_redirected_to page
    post groups_path, params: { shop_option_group: { key: [ "a" ], label: { x: "y" } } } # nothing but arrays and hashes: the same as no form
    assert_redirected_to page
    assert_match(/incomplete/, flash[:alert])
    assert_equal 1, ShopOptionGroup.count
    patch groups_path("colour"), params: { shop_option_group: { label: [ "a", "b" ], position: "99999999999" } }
    assert_response :unprocessable_content
    assert_select "#group-colour"
    assert_equal "Colour", ShopOptionGroup.find_by!(key: "colour").label
    get "/admin/shop/tshirt/options/groups/missing/options/none"
    assert_response :not_found
    patch groups_path("missing")
    assert_response :not_found
  end

  test "archiving and restoring a group writes the audit rows, the shop sees it at once, and doing it twice changes nothing" do
    shop = make_options_shop!
    with_feature(:shop_options) do
      assert_equal %w[colour size], Prize.find("tshirt").active_option_groups.map(&:key)
      patch "#{groups_path('size')}/archive", params: { lock_version: shop.size.lock_version }
      assert_redirected_to "#{page}#group-size"
      assert_not shop.size.reload.active
      assert_equal %w[colour], Prize.find("tshirt").active_option_groups.map(&:key)
      patch "#{groups_path('size')}/archive"
      assert_match(/already archived/, flash[:notice])
      patch "#{groups_path('size')}/restore", params: { lock_version: shop.size.reload.lock_version }
      assert shop.size.reload.active
      assert_equal %w[colour size], Prize.find("tshirt").active_option_groups.map(&:key)
    end
    assert_equal [ 1, 1 ], [ audit_rows("shop_option_group_archived").count, audit_rows("shop_option_group_restored").count ]
  end

  test "restoring a group whose name an active group now uses is refused with the reason" do
    shop = make_options_shop!
    shop.size.update!(active: false)
    make_group!("tshirt", key: "size2", label: "Size")
    patch "#{groups_path('size')}/restore"
    assert_redirected_to "#{page}#group-size"
    assert_match(/already used by another group/, flash[:alert])
    assert_not shop.size.reload.active
    assert_equal 0, audit_rows("shop_option_group_restored").count
  end

  test "an unused group is deleted with its choices; a used one never is, and nothing is written" do
    shop = make_options_shop!
    delete groups_path("size")
    assert_redirected_to page
    assert_nil ShopOptionGroup.find_by(key: "size")
    assert_equal 0, ShopOption.where(key: %w[s m l]).count
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "size" }, audit_rows("shop_option_group_deleted").sole.metadata)

    used!(shop.black)
    delete groups_path("colour")
    assert_redirected_to "#{page}#group-colour"
    assert_match(/Orders used this group.*Archive it instead/, flash[:alert])
    assert ShopOptionGroup.exists?(key: "colour")
    assert_equal 2, ShopOption.where(shop_option_group_id: shop.colour.id).count, "its choices are still there"
    assert_equal 1, audit_rows("shop_option_group_deleted").count
  end

  test "a group is still protected when an order slips in after the check: the database refuses and the page says so" do
    shop = make_options_shop!
    used!(shop.black)
    [ ShopOptionGroup, ShopOption ].each { |model| model.class_eval { alias_method :checked_destroyable?, :destroyable?; define_method(:destroyable?) { true } } }
    delete groups_path("colour")
    assert_redirected_to "#{page}#group-colour"
    assert_match(/An order just used Colour.*Archive it instead/, flash[:alert])
    assert ShopOptionGroup.exists?(key: "colour")
    assert_equal 2, ShopOption.where(shop_option_group_id: shop.colour.id).count
    assert_equal 0, audit_rows("shop_option_group_deleted").count
  ensure
    [ ShopOptionGroup, ShopOption ].each { |model| model.class_eval { alias_method :destroyable?, :checked_destroyable? } }
  end

  # --- choices ---

  test "adding a choice with extra coins writes it last, shows to players at once, and audits keys and the amount" do
    group = make_group!("tshirt", key: "colour", label: "Colour")
    make_option!(group, key: "black", position: 3)
    post options_path("colour"), params: { shop_option: { key: "red", label: "Red", coins_delta: "5" } }
    assert_redirected_to "#{page}#group-colour"
    red = ShopOption.find_by!(key: "red")
    assert_equal [ 5, 4 ], [ red.coins_delta, red.position ]
    row = audit_rows("shop_option_created").sole
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "colour", "option_key" => "red", "coins_delta" => 5, "extra_cost_cents" => 0, "picture" => false }, row.metadata)
    with_feature(:shop_options) { assert_equal [ [ "black", 0 ], [ "red", 5 ] ], Prize.find("tshirt").option_groups.first.options.map { |option| [ option.key, option.coins_delta ] } }
    post options_path("colour"), params: { shop_option: { key: "green", label: "Green", coins_delta: "" } }
    assert_equal 0, ShopOption.find_by!(key: "green").coins_delta, "blank means no extra cost"
  end

  test "a choice can never discount, be too dear, repeat a key or name, or push a group past twenty" do
    group = make_group!("tshirt", key: "colour", label: "Colour")
    make_option!(group, key: "black", label: "Black")
    [ [ { key: "neg", label: "Neg", coins_delta: "-1" }, /Coins delta must be greater than or equal to 0/ ],
      [ { key: "big", label: "Big", coins_delta: (ShopItem::COINS_MAX + 1).to_s }, /less than or equal to/ ],
      [ { key: "word", label: "Word", coins_delta: "lots" }, /is not a number/ ],
      [ { key: "huge", label: "Huge", coins_delta: "99999999999999999999" }, /less than or equal to/ ],
      [ { key: "black", label: "Other", coins_delta: "0" }, /already used by another choice/ ],
      [ { key: "other", label: "BLACK", coins_delta: "0" }, /Label is already used/ ],
      [ { key: "Bad Key", label: "Okay", coins_delta: "0" }, /Key can only use lowercase/ ] ].each do |fields, message|
      post options_path("colour"), params: { shop_option: fields }
      assert_response :unprocessable_content, fields.inspect
      assert_select ".error-summary li", text: message
    end
    assert_equal 1, ShopOption.count
    19.times { |index| make_option!(group, key: "c#{index}") }
    get page
    assert_select "#new-option-colour-title ~ p", text: /at most 20 choices/
    post options_path("colour"), params: { shop_option: { key: "last", label: "Last" } }
    assert_response :unprocessable_content
    assert_equal 20, ShopOption.count
  end

  test "a refused choice edit keeps the typed values in that row" do
    group = make_group!("tshirt", key: "colour", label: "Colour")
    red = make_option!(group, key: "red", label: "Red")
    patch options_path("colour", "red"), params: { shop_option: { label: "Crimson", coins_delta: "-3", lock_version: red.lock_version } }
    assert_response :unprocessable_content
    assert_select "#option-colour-red-label[value=Crimson]"
    assert_select "#option-colour-red-delta[value='-3']"
    assert_equal "Red", red.reload.label
  end

  test "a refused choice keeps what was typed in that group's add form" do
    make_options_shop!
    post options_path("colour"), params: { shop_option: { key: "pink", label: "Pink", coins_delta: "-4" } }
    assert_response :unprocessable_content
    assert_select "#new-option-colour-key[value=pink]"
    assert_select "#new-option-colour-label[value=Pink]"
    assert_select "#new-option-colour-delta[value='-4']"
    assert_select "#new-option-size-key[value=pink]", 0
  end

  test "changing the extra coins and the label saves, audits the amounts, and an order made before keeps its own copy" do
    shop = make_options_shop!
    order = used!(shop.red)
    patch options_path("colour", "red"), params: { shop_option: { label: "Crimson", coins_delta: "9", position: "2", lock_version: shop.red.lock_version } }
    assert_redirected_to "#{page}#group-colour"
    shop.red.reload
    assert_equal [ "Crimson", 9, 2 ], [ shop.red.label, shop.red.coins_delta, shop.red.position ]
    row = audit_rows("shop_option_updated").sole
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "colour", "option_key" => "red", "changed" => "label coins_delta position", "coins_before" => 5, "coins_after" => 9 }, row.metadata)
    assert_not_includes row.metadata.to_json, "Crimson"
    snapshot = order.reload.option_lines.sole
    assert_equal [ "Red", 5 ], [ snapshot.option_label, snapshot.coins_delta ]
  end

  test "the extra cost in dollars and the extra coins before a sale: shown, saved as cents and coins, audited as numbers, players never see the cost" do
    shop = make_options_shop!
    get page
    assert_select "input#option-colour-red-cost[form=option-colour-red-form][name='shop_option[extra_cost_usd]'][value='0.00']"
    assert_select "input#option-colour-red-was[form=option-colour-red-form][name='shop_option[was_coins_delta]']"
    assert_select "label[for=option-colour-red-cost]", text: /Extra cost to Hack Club in US dollars for Red/
    patch options_path("colour", "red"), params: { shop_option: { extra_cost_usd: "$15.50", was_coins_delta: "9", lock_version: shop.red.lock_version } }
    assert_redirected_to "#{page}#group-colour"
    assert_equal [ 1550, 9, 5 ], shop.red.reload.values_at(:extra_cost_cents, :was_coins_delta, :coins_delta)
    row = audit_rows("shop_option_updated").sole
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "colour", "option_key" => "red", "changed" => "extra_cost_cents was_coins_delta",
                   "extra_cost_cents_before" => 0, "extra_cost_cents_after" => 1550, "was_coins_delta_before" => nil, "was_coins_delta_after" => 9 }, row.metadata)
    assert_empty AdminAudit::Metadata.problems(row.metadata)
    get page
    assert_select "input#option-colour-red-cost[value='15.50']"
    # clearing "before the sale" ends that choice's sale; a blank or mistyped cost is refused, never read as 0
    patch options_path("colour", "red"), params: { shop_option: { was_coins_delta: "", lock_version: shop.red.reload.lock_version } }
    assert_nil shop.red.reload.was_coins_delta
    [ "", "fifteen", "-1" ].each do |typed|
      patch options_path("colour", "red"), params: { shop_option: { extra_cost_usd: typed, lock_version: shop.red.reload.lock_version } }
      assert_response :unprocessable_content
      assert_select ".error-summary li", text: /Extra cost must be a dollar amount/
      assert_select "#option-colour-red-cost[value='#{typed}']"
    end
    patch options_path("colour", "red"), params: { shop_option: { was_coins_delta: "5", lock_version: shop.red.reload.lock_version } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /Extra coins before the sale must be more than the extra coins \(5\)/
    assert_equal 1550, shop.red.reload.extra_cost_cents
    with_feature(:shop_options) do
      sign_in_as @buyer
      get "/shop/items/tshirt"
      assert_no_match(/15\.50|1550/, response.body)
    end
  end

  test "a new choice can start with an extra cost and on sale; a blank cost is none" do
    make_options_shop!
    post options_path("colour"), params: { shop_option: { key: "white", label: "White", coins_delta: "100", extra_cost_usd: "40", was_coins_delta: "150" } }
    white = ShopOption.find_by!(key: "white")
    assert_equal [ 4000, 150 ], white.values_at(:extra_cost_cents, :was_coins_delta)
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "colour", "option_key" => "white", "coins_delta" => 100, "extra_cost_cents" => 4000, "picture" => false,
                   "was_coins_delta" => 150 }, audit_rows("shop_option_created").sole.metadata)
    post options_path("colour"), params: { shop_option: { key: "green", label: "Green", extra_cost_usd: "" } }
    assert_equal 0, ShopOption.find_by!(key: "green").extra_cost_cents
    post options_path("colour"), params: { shop_option: { key: "blue", label: "Blue", extra_cost_usd: "a lot" } }
    assert_response :unprocessable_content
    assert_select "#new-option-colour-cost[value='a lot']"
    assert_nil ShopOption.find_by(key: "blue")
  end

  test "two admins saving the same choice: the second is told and nothing is overwritten" do
    shop = make_options_shop!
    stale = shop.red.lock_version
    patch options_path("colour", "red"), params: { shop_option: { coins_delta: "6", lock_version: stale } }
    patch options_path("colour", "red"), params: { shop_option: { coins_delta: "99", lock_version: stale } }
    assert_match(/Someone else changed Red while you were editing/, flash[:alert])
    assert_equal 6, shop.red.reload.coins_delta
    patch "#{options_path('colour', 'red')}/archive", params: { lock_version: stale }
    assert_match(/Someone else changed Red/, flash[:alert])
    assert shop.red.reload.active
  end

  test "archiving a choice hides it from players but an order that holds it keeps it; restoring brings it back" do
    shop = make_options_shop!
    order = used!(shop.red)
    with_feature(:shop_options) do
      patch "#{options_path('colour', 'red')}/archive", params: { lock_version: shop.red.lock_version }
      assert_redirected_to "#{page}#group-colour"
      assert_equal %w[black], Prize.find("tshirt").active_option_groups.first.options.map(&:key)
      assert_equal "Red", order.reload.option_lines.sole.option_label
      patch "#{options_path('colour', 'red')}/archive"
      assert_match(/already archived/, flash[:notice])
      patch "#{options_path('colour', 'red')}/restore", params: { lock_version: shop.red.reload.lock_version }
      assert_equal %w[black red], Prize.find("tshirt").active_option_groups.first.options.map(&:key)
    end
    assert_equal [ 1, 1 ], [ audit_rows("shop_option_archived").count, audit_rows("shop_option_restored").count ]
  end

  test "deleting a choice: allowed when no order used it, refused with a reason when one did, and kept by the database in a race" do
    shop = make_options_shop!
    used!(shop.red)
    delete options_path("colour", "black")
    assert_redirected_to "#{page}#group-colour"
    assert_nil ShopOption.find_by(key: "black")
    assert_equal({ "shop_item_key" => "tshirt", "group_key" => "colour", "option_key" => "black" }, audit_rows("shop_option_deleted").sole.metadata)

    delete options_path("colour", "red")
    assert_match(/Orders used this choice.*Archive it instead/, flash[:alert])
    assert ShopOption.exists?(key: "red")

    ShopOption.class_eval { alias_method :checked_destroyable?, :destroyable?; define_method(:destroyable?) { true } }
    delete options_path("colour", "red")
    assert_match(/An order just used Red/, flash[:alert])
    assert ShopOption.exists?(key: "red")
    assert_equal 1, audit_rows("shop_option_deleted").count
  ensure
    ShopOption.class_eval { alias_method :destroyable?, :checked_destroyable? if method_defined?(:checked_destroyable?) }
  end

  test "an option that was changed away from on an order is still 'used': it cannot be deleted" do
    shop = make_options_shop!
    order = used!(shop.black)
    OrderOptionSelection.supersede!(order.option_selections.pluck(:id), 1)
    assert_empty order.reload.option_lines
    delete options_path("colour", "black")
    assert_match(/Orders used this choice/, flash[:alert])
    assert ShopOption.exists?(key: "black")
  end

  test "no audit row for any option edit holds a label, even one that looks like a person" do
    make_group!("tshirt", key: "colour", label: "Pat Teen")
    post options_path("colour"), params: { shop_option: { key: "pat", label: "Pat Teen", coins_delta: "1" } }
    patch options_path("colour", "pat"), params: { shop_option: { label: "pat@example.test", coins_delta: "2" } }
    patch groups_path("colour"), params: { shop_option_group: { label: "Sam Teen" } }
    rows = audit_rows.where("action LIKE 'shop_option%'")
    assert_equal 3, rows.count
    rows.each do |row|
      assert_empty AdminAudit::Metadata.problems(row.metadata)
      assert_no_match(/Pat|Sam|example/, row.metadata.to_json)
    end
  end
end
