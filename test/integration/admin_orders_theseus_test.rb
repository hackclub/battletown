require "test_helper"
require_relative "../support/theseus_stub_helper"
require_relative "../support/admin_sign_in"

# The "Send to Theseus" panel on the staff order queue: who may press it, what it shows, what it does to the waiting free stickers, and what it says
# when something could not be sent. Never the real Theseus.
class AdminOrdersTheseusTest < ActionDispatch::IntegrationTest
  include TheseusStubHelper
  include AdminSignIn

  setup do
    setup_orders_world
    @a = sticker_order
    @b = sticker_order
    @no_address = sticker_order(address: false)
  end

  teardown { teardown_orders_world }

  def as_staff = sign_in_as(@staff)

  test "signed-out visitors and non-admins get a 404 and nothing is sent or changed" do
    post send_to_theseus_admin_orders_path
    assert_response :not_found
    sign_in_as @buyer
    post send_to_theseus_admin_orders_path
    assert_response :not_found

    assert_empty @theseus.requests
    assert_equal %w[requested] * 2, [ @a, @b ].map { |order| order.reload.status }
  end

  test "the queue page shows how many are ready, how many have no address, the queue's name and a button" do
    as_staff
    get admin_orders_path

    assert_response :success
    assert_select "#theseus-ready-count", text: "2"
    assert_select "#theseus-title", text: /send to Theseus/i
    assert_select "section[aria-labelledby=theseus-title]", text: /battletown-free-stickers/
    assert_select "section[aria-labelledby=theseus-title]", text: /1 more has no address/
    assert_select "form[action=?] button", send_to_theseus_admin_orders_path, text: "Send 2 to Theseus"
    assert_select "form[action=?] button[disabled]", send_to_theseus_admin_orders_path, 0
    assert_no_match(/#{FakeTheseus::KEY}/, response.body)
  end

  test "with nothing ready the button is there but off" do
    [ @a, @b ].each { |order| Orders::Hold.call(order: order, by: @staff, as: :staff) }
    as_staff
    get admin_orders_path

    assert_select "#theseus-ready-count", text: "0"
    assert_select "form[action=?] button[disabled]", send_to_theseus_admin_orders_path, text: "Send 0 to Theseus"
  end

  test "with no API key the page says Theseus is not set up and has no button, and pressing it sends nothing" do
    ENV.delete("THESEUS_API_KEY")
    as_staff
    get admin_orders_path
    assert_select "#theseus-problem", text: /THESEUS_API_KEY is missing/
    assert_select "form[action=?]", send_to_theseus_admin_orders_path, 0

    post send_to_theseus_admin_orders_path
    assert_redirected_to admin_orders_path
    assert_match(/THESEUS_API_KEY is missing/, flash[:alert])
    assert_empty @theseus.requests
    assert_empty AdminAuditEvent.where(action: "orders_sent_to_theseus")
  end

  test "pressing it sends every ready sticker, marks them fulfilled, tells staff, and leaves the one without an address alone" do
    as_staff
    post send_to_theseus_admin_orders_path

    assert_redirected_to admin_orders_path
    assert_equal 303, response.status
    assert_equal "Sent 2 letters to Theseus and marked them fulfilled.", flash[:notice]
    assert_nil flash[:alert]
    assert_equal %w[fulfilled] * 2, [ @a, @b ].map { |order| order.reload.status }
    assert_predicate @no_address.reload, :requested?
    assert_equal 2, @theseus.letters.size

    follow_redirect!
    assert_select "#theseus-ready-count", text: "0"
    assert_select "section[aria-labelledby=theseus-title]", text: /1 more has no address/
  end

  test "an order that cannot be sent is listed on the page, with what to do, until the next page load; the rest go" do
    bad = sticker_order(state: "")
    as_staff
    post send_to_theseus_admin_orders_path

    assert_equal "Sent 2 letters to Theseus and marked them fulfilled.", flash[:notice]
    assert_equal "1 order could not be sent and is still requested: see the list below.", flash[:alert]
    assert_predicate bad.reload, :requested?

    follow_redirect!
    assert_select "#theseus-failures li", count: 1, text: "Order ##{bad.id}: Theseus needs a state and a postal code on the address (missing: state). To fix: ask the buyer to change the address, or put the order on hold or cancel it."
    assert_select ".toasts .flash", text: /could not be sent/ # the short alert is a toast; the list is not
    assert_select ".toasts .flash", text: /Theseus needs a state/, count: 0

    get admin_orders_path
    assert_select "#theseus-failures", count: 0
  end

  test "a failure that is not about the address says to press the button again, and a refusal says to look at the address" do
    @theseus.on_post { |_request, _fake| [ 422, { "error" => "Validation failed", "details" => [ "Country can't be blank" ] } ] }
    as_staff
    post send_to_theseus_admin_orders_path # the first order is refused by Theseus; the second is sent
    follow_redirect!
    assert_match(/Country can't be blank. To fix: ask the buyer to change the address/, css_select("#theseus-failures li").sole.text)

    stub_method(Orders::SendToTheseus::TheseusFulfil, :call, ->(**) { raise ActiveRecord::StatementInvalid, "x" }) do
      post send_to_theseus_admin_orders_path # the refused order goes again: Theseus takes it, but the fulfil fails
    end
    follow_redirect!
    assert_match(/ActiveRecord::StatementInvalid. To fix: press the button again/, css_select("#theseus-failures li").sole.text)
  end

  test "a bad queue name on the server says so on the page and the button is not shown" do
    ENV["THESEUS_QUEUE"] = "Free Stickers"
    as_staff
    get admin_orders_path
    assert_select "#theseus-problem", text: /THESEUS_QUEUE/
    assert_select "form[action=?]", send_to_theseus_admin_orders_path, 0

    post send_to_theseus_admin_orders_path
    assert_match(/THESEUS_QUEUE/, flash[:alert])
    assert_empty @theseus.requests
  end

  test "the queue's filters survive the send, on the button and in the redirect" do
    as_staff
    get admin_orders_path(status: "requested", q: "sticker")
    assert_select "form[action=?] input[name=status][value=requested]", send_to_theseus_admin_orders_path
    assert_select "form[action=?] input[name=q][value=sticker]", send_to_theseus_admin_orders_path

    post send_to_theseus_admin_orders_path, params: { status: "requested", q: "sticker" }
    assert_redirected_to admin_orders_path(status: "requested", q: "sticker")
  end

  test "a refused key stops the run and says so" do
    @theseus.on_post { |_request, _fake| [ 403, { "error" => "not_authorized" } ] }
    as_staff
    post send_to_theseus_admin_orders_path

    assert_nil flash[:notice]
    assert_match(/Theseus refused our API key/, flash[:alert])
    assert_nil flash[Orders::TheseusBatch::FLASH], "the run stopped; it is not listed as a failed order"
    assert_equal %w[requested] * 2, [ @a, @b ].map { |order| order.reload.status }
  end

  test "pressing it with nothing waiting says nothing was waiting" do
    as_staff
    post send_to_theseus_admin_orders_path
    post send_to_theseus_admin_orders_path

    assert_equal "Nothing was waiting.", flash[:notice]
  end

  test "the run is in the audit trail with counts only, and each order's own page shows who sent it" do
    as_staff
    post send_to_theseus_admin_orders_path

    audit = AdminAuditEvent.where(action: "orders_sent_to_theseus").sole
    assert_equal({ "sent" => 2, "already_there" => 0, "skipped" => 0, "failed" => 0, "left" => 0, "stopped" => nil }, audit.metadata)
    get admin_order_path(@a)
    assert_select "body", text: /Sent to Theseus \(letter ltr!fake0001\)/
  end
end
