require "test_helper"
require_relative "../../support/orders_helper"
require_relative "../../support/shop_options_helper"
require "csv"

class Orders::CsvExportTest < ActiveSupport::TestCase
  include OrdersTestHelper
  include ShopOptionsHelper

  setup do
    setup_orders_world
    @buyer.update_columns(display_name: "Pat Buyer", slack_id: "U0EXPORT01")
  end
  teardown { teardown_orders_world }

  def export(scope: Order.queue_order, **options) = Orders::CsvExport.new(scope: scope, **options)

  def parse(export) = CSV.parse(export.each_line.to_a.join, headers: true)

  test "the default columns hold no name, no Slack id, no email and no tracking number" do
    order_in("shipped")
    table = parse(export)
    assert_equal %w[order_id created_at status item_name coins kind tracking_carrier age_days cost_usd cost_region cost_estimated paid_usd options], table.headers # the choices column is always last
    row = table.first
    assert_equal [ "shipped", Prize.find("tshirt").name, "50", "purchase", "ups", "0" ], row.values_at("status", "item_name", "coins", "kind", "tracking_carrier", "age_days")
    text = export.each_line.to_a.join
    assert_no_match(/Pat Buyer|U0EXPORT01|@|1Z999AA10123456784/, text)
  end

  test "contact columns are added only on request" do
    order_in("requested")
    table = parse(export(include_contact: true))
    assert_equal %w[display_name slack_id ship_country cost_usd cost_region cost_estimated paid_usd options], table.headers.last(8)
    assert_equal [ "Pat Buyer", "U0EXPORT01", "" ], table.first.values_at("display_name", "slack_id", "ship_country")
  end

  test "every cell is quoted, lines end with CRLF, and line breaks inside a cell become spaces" do
    order = order_for
    order.update_columns(prize_name: "Two\nline\r\nname")
    lines = export.each_line.to_a
    assert lines.all? { |line| line.end_with?("\r\n") }
    assert_includes lines.last, %("Two line name")
    assert lines.last.split(",").all? { |cell| cell.start_with?('"') }
  end

  test "formula injection is neutralised in every cell, with and without spaces in front" do
    %w[= + - @].each do |sign|
      assert_equal %("'#{sign}cmd|' /C calc'!A0"), Orders::CsvExport.cell("#{sign}cmd|' /C calc'!A0"), sign
    end
    assert_equal %("'\tcmd"), Orders::CsvExport.cell("\tcmd")
    assert_equal %("'  =1+1"), Orders::CsvExport.cell("  =1+1")
    assert_equal %("safe = fine"), Orders::CsvExport.cell("safe = fine")
    assert_equal %("5"), Orders::CsvExport.cell(5)
    assert_equal %("say ""hi"""), Orders::CsvExport.cell('say "hi"')

    order = order_for
    order.update_columns(prize_name: "=HYPERLINK(\"http://evil.test\")")
    @buyer.update_columns(display_name: "+SUM(A1)", slack_id: "@everyone")
    text = export(include_contact: true).each_line.to_a.join
    assert_includes text, %("'=HYPERLINK(""http://evil.test"")")
    assert_includes text, %("'+SUM(A1)")
    assert_includes text, %("'@everyone")
    assert_no_match(/(^|,)"[=+@-]/, text)
  end

  test "the cap cuts the rows and says so" do
    give_coins(@buyer, 1000)
    3.times { order_for(@buyer, prize: "custom_sticker") }
    capped = export(max: 2)
    assert_equal 2, parse(capped).size
    assert_predicate capped, :truncated?
    assert_equal 2, capped.row_count
    whole = export(max: 10)
    assert_not whole.truncated?
    assert_equal Order.count, whole.row_count
  end

  test "the audit metadata has the filter, the options and the row count, and no names" do
    order_for
    metadata = export(scope: Order.where(status: "requested"), include_contact: true).audit_metadata({ status: "requested", kind: nil, q: "T-shirt" })
    assert_equal({ filter_status: "requested", filter_kind: nil, filter_query: "T-shirt", include_contact: true, row_count: 1, truncated: false }, metadata)
    assert_nil export.audit_metadata({ q: "someone@example.test" })[:filter_query], "a search that looks like an email is not recorded"
    assert_nil export.audit_metadata({ q: "x" * 61 })[:filter_query]
  end

  test "rows come in queue order: requested, on hold, shipped, then the rest" do
    done = order_in("fulfilled")
    shipped = order_in("shipped")
    held = order_in("on_hold")
    waiting = order_in("requested")
    ids = parse(export).map { |row| row["order_id"].to_i }
    assert_equal [ waiting.id, held.id, shipped.id, done.id ], ids
  end

  test "a big export streams in slices without loading every row at once" do
    ids = Array.new(3) { order_for(@buyer, prize: "custom_sticker").id }
    slices = []
    callback = ->(*, payload) { slices << payload[:sql] if payload[:sql].match?(/FROM "orders" WHERE "orders"."id" (IN|= ANY|=)/) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      stub_slice(2) { parse(export) }
    end
    assert_operator slices.size, :>=, 2
    assert_equal ids.size, Order.where(id: ids).count
  end

  # --- choices (colour, size) ---

  def place_with(picks, **rest) = Shop::Purchase.call(user: @buyer, prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), options: picks, **rest)

  test "the options column is last, with and without contact columns, and holds the group and the choice" do
    shop = make_options_shop!
    with_feature(:shop_options) { place_with({ "colour" => "red", "size" => "m" }) }
    plain = parse(export)
    assert_equal "options", plain.headers.last
    assert_equal "Colour: Red; Size: M", plain.first["options"]
    with_contact = parse(export(include_contact: true))
    assert_equal %w[display_name slack_id ship_country cost_usd cost_region cost_estimated paid_usd options], with_contact.headers.last(8)
    assert_equal "Colour: Red; Size: M", with_contact.first["options"]
    assert_equal shop.item.coins + 5, plain.first["coins"].to_i, "the coins column is the total paid"
  end

  test "an order placed before options existed, or with no choices, has an empty options cell" do
    make_options_shop!
    order_for # no options
    Order.create!(user: @buyer, prize_key: "tshirt", prize_name: "8BitDo Pro 2", coins: 50, kind: "purchase", idempotency_key: "legacy")
    assert_equal [ "", "" ], parse(export).map { |row| row["options"] }
  end

  test "a label that starts like a formula leaves the file as text" do
    shop = make_options_shop!
    order = order_for
    select!(order, shop.black)
    # A label can't start like a formula through the admin form's checks alone, so write it as it would stand and see that the file guards it.
    OrderOptionSelection.where(order_id: order.id).update_all(group_label: "=1+1", option_label: "@SUM(A1)")
    assert_equal "'=1+1: @SUM(A1)", parse(export).first["options"]
    assert_includes export.each_line.to_a.last, %("'=1+1: @SUM(A1)")
  end

  test "the file shows the order's own copy of its choices: a rename or an archive since changes nothing" do
    shop = make_options_shop!
    with_feature(:shop_options) { place_with({ "colour" => "black" }) }
    shop.black.update!(label: "Jet", active: false)
    shop.colour.update!(label: "Shade")
    assert_equal "Colour: Black", parse(export).first["options"]
  end

  test "reading the choices costs a query for the whole slice, not one per order" do
    shop = make_options_shop!
    give_coins(@buyer, 5000)
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" } # cached ones count too: the query cache would hide a per-row query
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { export.each_line.to_a }
      queries
    end
    3.times { select!(order_for, shop.black) }
    few = count.call
    9.times { select!(order_for, shop.red) }
    assert_equal few, count.call, "queries grew with the number of orders"
  end

  private

  def stub_slice(size)
    original = Orders::CsvExport::SLICE
    Orders::CsvExport.send(:remove_const, :SLICE)
    Orders::CsvExport.const_set(:SLICE, size)
    yield
  ensure
    Orders::CsvExport.send(:remove_const, :SLICE)
    Orders::CsvExport.const_set(:SLICE, original)
  end
end
