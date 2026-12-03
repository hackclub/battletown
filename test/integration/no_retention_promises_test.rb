require "test_helper"
require_relative "../support/orders_helper"
require_relative "../support/hca_address_helper"

# Players are not promised how long their shipping address or their Hack Club Auth sign-in token is kept, or when either is deleted (the
# owner, 2026-12-03). Nothing deletes them on a schedule any more either, and the pages promise neither a deletion nor keeping them.
# A sentence is flagged only when it names an address or a token AND talks about keeping or deleting it for a time, so ordinary copy
# ("Last 7 days", "Delete project") is not caught.
class NoRetentionPromisesTest < ActionDispatch::IntegrationTest
  include OrdersTestHelper
  include HcaAddressHelper

  SUBJECT = /\baddress(es)?\b|\btokens?\b|sign-in|Hack Club Auth/i
  # Each way of promising a retention period or a deletion, kept apart so the self-test can show every one of them catches something.
  RETENTION_WAYS = {
    period: /\b(\d+|thirty|a few|several)\s+(days?|weeks?|months?)\b/i,
    after_shipping: /\bafter\s+it\s+(ships|is\s+shipped|is\s+sent|is\s+delivered)\b/i,
    then_delete: /\bthen\s+(we\s+)?delete\b/i,
    we_delete: /\bwe(?:'ll|\s+will)?\s+delete\b/i,
    delete_it: /\bdelete[sd]?\s+(it|them)\b|\bdelete[sd]?\s+your\s+(address|token|sign-in)/i,
    is_deleted: /\b(is|are|gets?|will\s+be)\s+deleted\b/i,
    keep_for: /\bkeep\s+(it|them)\s+for\b/i,
    kept_for: /\bkept\s+for\b/i,
    we_keep: /\bwe\s+keep\s+(it|them|your)\b/i,
    purge: /\bpurg/i,
    forget: /\bforg[eo]t/i,
    retention: /\bretention\b|\bretain/i
  }.freeze
  RETENTION = Regexp.union(RETENTION_WAYS.values)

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
      "We keep your sign-in token for 30 days.",
      "Your address is deleted after it ships.",
      "Your address is deleted a few days after it ships.",
      "We post to your address. Then we delete it.",
      "We post to your address. We keep it for a month." ].each do |old|
      assert_not_empty promises_in(old), old
    end
  end

  # One sentence per way, each matching that way and no other, after a sentence that names the address: every way has teeth.
  test "every way of promising is caught on its own" do
    lead = "We post your prize to your address."
    samples = {
      period: "We hold it for a few weeks.", after_shipping: "It goes after it ships.", then_delete: "Then delete the copy.",
      we_delete: "We delete the copy at some point.", delete_it: "Staff delete it later.", is_deleted: "It is deleted later.",
      keep_for: "Staff keep them for a while.", kept_for: "It is kept for a while.", we_keep: "We keep your details safe.",
      purge: "Old ones are purged.", forget: "Then we forget them.", retention: "Our retention rules apply."
    }
    assert_equal RETENTION_WAYS.keys.sort, samples.keys.sort
    assert_no_match RETENTION, lead
    samples.each do |way, sample|
      assert_equal [ way ], RETENTION_WAYS.select { |_, pattern| sample.match?(pattern) }.keys, sample
      assert_equal [ sample ], promises_in("#{lead} #{sample}"), sample
      assert_empty promises_in("Your last week was great. #{sample}"), "#{sample} without an address or a token nearby is ordinary copy"
    end
  end

  test "ordinary copy is not flagged" do
    [ "Your last 7 days. Delete project. We only use your address to post your prize.",
      "We only use your address to post your prize. Delete my account.",
      "Sign in again to load your addresses. Archiving hides a project; deleting removes it for good.",
      "We keep a small copy of the picture and refresh it once a day. Turn this off and the copy is deleted." ].each do |copy|
      assert_empty promises_in(copy), copy
    end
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
