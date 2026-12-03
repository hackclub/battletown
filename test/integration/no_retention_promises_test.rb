require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/hca_address_helper"

# Players are not promised how long their shipping address or their Hack Club Auth sign-in token is kept, or when either is deleted (the
# owner, 2026-12-03). The deletion jobs still run (Orders::PurgeAddresses, hca:purge_credentials); the pages just say nothing about it.
# A sentence is flagged only when it names an address or a token AND talks about keeping or deleting it for a time, so ordinary copy
# ("Last 7 days", "Delete project") is not caught.
class NoRetentionPromisesTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include HcaAddressHelper

  SUBJECT = /\baddress(es)?\b|\btokens?\b|sign-in|Hack Club Auth/i
  RETENTION = /\b(\d+|thirty|a few)\s+days?\b|\bafter it (ships|is shipped|is sent)\b|\bthen (we )?delete\b|\bwe(?:'ll| will)? delete\b|
    \bdelete[sd]?\s+(it|them|your)\b|\bkeep\s+(it|them)\s+for\b|\bwe keep (it|them|your)\b|\bpurg|\bforg[eo]t|\bretention\b|\bretain/ix

  # The sentences of `text` that read as a retention promise about an address or a token ("We only use your address ... We keep it for
  # 30 days" names the address one sentence earlier, so the sentence before counts too).
  def promises_in(text)
    sentences = text.gsub(/\s+/, " ").split(/(?<=[.!?])\s+/)
    sentences.each_with_index.filter_map do |sentence, i|
      sentence if sentence.match?(RETENTION) && [ sentence, (sentences[i - 1] if i.positive?) ].compact.any? { |s| s.match?(SUBJECT) }
    end
  end

  def assert_no_promise(text, where)
    assert_empty promises_in(text), "#{where} promises players how long we keep their address or token"
  end

  def assert_page_has_no_promise(where)
    assert_response :success
    assert_no_promise(Nokogiri::HTML(response.body).css("body").text, where)
  end

  setup do
    setup_orders_world(coins: 500)
    @buyer.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4)
  end

  teardown do
    teardown_orders_world
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "the check itself catches the copy that was removed" do
    [ "We only use your address to post your prize. We keep it for 30 days after it ships, then delete it.",
      "The order has been sent, so the address can't be changed. We delete it 30 days after it ships.",
      "That took a while, so we forgot your addresses to keep them safe.",
      "We keep your sign-in token for 30 days." ].each do |old|
      assert_not_empty promises_in(old), old
    end
    assert_empty promises_in("Your last 7 days. Delete project. We only use your address to post your prize.")
  end

  test "the buyer's order page, the address step and the other player pages make no retention promise" do
    get root_path # the landing page, signed out (signed in it sends you to the dashboard)
    assert_page_has_no_promise("The landing page")
    sign_in_for_address(@buyer, token: nil)

    { "requested" => order_for(address: true), "on hold" => order_in("on_hold"), "shipped" => order_in("shipped") }.each do |label, order|
      give_address!(order) unless order.address
      get order_path(order)
      assert_select ".shop-ship-to address", 1, label
      assert_page_has_no_promise("The #{label} order page")
    end

    draft = SecureRandom.hex(16)
    get shop_item_path("tshirt", draft: draft)
    assert_page_has_no_promise("The checkout page")
    offer_addresses!(@buyer, draft, [ hca_address("addr_home", primary: true) ])
    get_address_card(checkout_params(draft: draft))
    assert_select "select#address-choice", 1
    assert_page_has_no_promise("The address dropdown")
    get_address_card(checkout_params) # no token was kept at this sign-in: the sign in again state
    assert_select "#address-reauth", 1
    assert_page_has_no_promise("The sign in again state")

    [ settings_path, dashboard_path, your_orders_path, coding_time_docs_path ].each do |path|
      get path
      assert_page_has_no_promise(path)
    end
  end

  test "no player-facing template, error message or message template promises it either" do
    templates = Rails.root.glob("app/views/**/*.erb").reject { |path| path.to_s.match?(%r{app/views/(admin|dev)/}) }
    assert_operator templates.size, :>, 50
    templates.each do |path|
      text = path.read.gsub(/<%#.*?%>/m, " ").gsub(/<[^>]*>/m, " ") # ERB comments are notes for us, not copy
      assert_no_promise(text, path.relative_path_from(Rails.root).to_s)
    end

    errors = Orders.constants.map { |name| Orders.const_get(name) }.select { |klass| klass.is_a?(Class) && klass < Shop::Error }
    assert_includes errors, Orders::AddressOfferExpired
    errors.select { |klass| klass.instance_method(:initialize).arity <= 0 }.each { |klass| assert_no_promise(klass.new.message, klass.name) }

    copy = %w[config/notifications.yml config/nps_copy.yml].map { |file| YAML.load_file(Rails.root.join(file), aliases: true).to_s }
    assert_no_promise(copy.join(" "), "The notification and NPS copy")
  end
end
