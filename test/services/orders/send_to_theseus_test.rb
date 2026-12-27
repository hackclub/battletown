require "test_helper"
require_relative "../../support/theseus_stub_helper"

# One letter-mail order to Theseus: what is sent, what the order becomes, and that a refusal or an outage leaves it exactly as it was.
class Orders::SendToTheseusTest < ActiveSupport::TestCase
  include TheseusStubHelper

  setup do
    setup_orders_world
    @order = sticker_order
  end

  teardown { teardown_orders_world }

  def send_order(order = @order, **options) = Orders::SendToTheseus.call(order: order, by: @staff, **options)

  test "posts the letter to the queue, marks the order fulfilled with the letter id in its history, and audits it as via theseus" do
    outcome = send_order

    assert_predicate outcome, :sent?
    assert_equal "ltr!fake0001", outcome.letter_id
    assert_predicate @order.reload, :fulfilled?
    event = @order.events.where(action: "fulfilled").sole
    assert_equal [ "staff", @staff.id, "requested", "fulfilled" ], [ event.actor_kind, event.actor_id, event.from_status, event.to_status ]
    assert_equal "Sent to Theseus (letter ltr!fake0001).", event.note
    audit = AdminAuditEvent.where(action: "order_fulfilled", subject_id: @order.id).sole
    assert_equal "theseus", audit.metadata["via"]
  end

  test "sends the name split in two, the address lines, the email, the order and person ids, and nothing from the buyer's other data" do
    order = sticker_order(name: "Pat Q. Example", email: "pat.letters@example.com", line_2: "Flat 2", postal_code: "12345", country: "GB", state: "Kent")
    send_order(order)

    body = letter_body
    assert_equal "battletown-free-stickers", @theseus.letters.last[:queue]
    assert_equal({ "first_name" => "Pat", "last_name" => "Q. Example", "line_1" => "1 Example Street", "line_2" => "Flat 2", "city" => "Exampleville",
                   "state" => "Kent", "postal_code" => "12345", "country" => "GB" }, body["address"])
    assert_equal "pat.letters@example.com", body["recipient_email"]
    assert_equal "battletown_test_order_#{order.id}", body["idempotency_key"]
    assert_equal({ "battletown_order_id" => order.id, "battletown_user_id" => order.user_id, "item" => order.prize_key }, body["metadata"])
    refute_includes body.to_json, "+15555550123", "the phone number is not sent"
  end

  test "a single name is a first name only, and a missing email is left out" do
    order = sticker_order(name: "Pat")
    order.user.update_columns(email: nil)
    send_order(order)

    assert_equal({ "first_name" => "Pat" }, letter_body["address"].slice("first_name", "last_name"))
    refute letter_body.key?("recipient_email")
  end

  test "an order Theseus refuses is left requested with no history line and no audit row, and the outcome has Theseus's reason" do
    @theseus.on_post { |_request, _fake| [ 422, { "error" => "Validation failed", "details" => [ "Line 1 can't be blank" ] } ] }
    outcome = send_order

    assert_predicate outcome, :failed?
    assert_equal [ "refused", "Line 1 can't be blank" ], [ outcome.error_code, outcome.reason ]
    refute_predicate outcome, :systemic?
    assert_predicate @order.reload, :requested?
    assert_empty @order.events.where(action: "fulfilled")
    assert_empty AdminAuditEvent.where(action: "order_fulfilled", subject_id: @order.id)
  end

  test "an address with no state or no postal code is failed here without a request, because Theseus would refuse it, and nothing changes" do
    no_state = sticker_order(state: "")
    no_both = sticker_order(state: "", postal_code: "")
    outcomes = [ no_state, no_both ].map { |order| send_order(order) }

    assert_equal [ "address_incomplete" ] * 2, outcomes.map(&:error_code)
    assert_equal [ "Theseus needs a state and a postal code on the address (missing: state)",
                   "Theseus needs a state and a postal code on the address (missing: state and postal code)" ], outcomes.map(&:reason)
    assert_empty @theseus.requests
    assert_equal %w[requested] * 2, [ no_state, no_both ].map { |order| order.reload.status }
  end

  test "an error nobody planned for fails that order with the error's class only, rolls it back and does not raise" do
    boom = ->(**) { raise ActiveRecord::StatementInvalid, "PG: 1 Example Street +15555550123" }
    outcome = nil
    stub_method(Orders::SendToTheseus::TheseusFulfil, :call, boom) { outcome = send_order }

    assert_predicate outcome, :failed?
    assert_equal [ "unexpected", "ActiveRecord::StatementInvalid" ], [ outcome.error_code, outcome.reason ]
    refute_includes outcome.reason, "Example Street"
    assert_predicate @order.reload, :requested?
  end

  test "a bad queue name is a systemic Misconfigured failure, not an exception" do
    outcome = send_order(queue: "Free Stickers")

    assert_equal "misconfigured", outcome.error_code
    assert_predicate outcome, :systemic?
    assert_empty @theseus.requests
  end

  test "a letter already in Theseus (the first answer was lost) is found by its idempotency key and the order is marked fulfilled, with that said" do
    @theseus.on_post { |_request, _fake| :drop } # the letter is not made: the connection dies first; then make it as if it had been
    first = send_order
    assert_predicate first, :failed?
    assert_predicate @order.reload, :requested?

    @theseus.letters << { id: "ltr!earlier", queue: "battletown-free-stickers", body: { "idempotency_key" => "battletown_test_order_#{@order.id}" } }
    outcome = send_order

    assert_predicate outcome, :already_there?
    assert_predicate @order.reload, :fulfilled?
    assert_equal "Already in Theseus: a letter for this order was queued earlier.", @order.events.where(action: "fulfilled").sole.note
  end

  test "a letter already in Theseus whose order cannot be marked fulfilled is a not_marked failure, not an exception" do
    @theseus.letters << { id: "ltr!earlier", queue: "battletown-free-stickers", body: { "idempotency_key" => "battletown_test_order_#{@order.id}" } }
    outcome = Orders::SendToTheseus.call(order: @order, by: @buyer)

    assert_equal "not_marked", outcome.error_code
    assert_predicate @order.reload, :requested?
  end

  test "pressing it twice makes one letter: the second finds the order no longer waiting and sends nothing" do
    send_order
    outcome = send_order(Order.find(@order.id))

    assert_predicate outcome, :skipped?
    assert_equal "No longer waiting.", outcome.reason
    assert_equal 1, @theseus.letters.size
  end

  test "an order on hold, cancelled or without an address is never sent" do
    held = sticker_order
    Orders::Hold.call(order: held, by: @staff, as: :staff)
    cancelled = sticker_order
    Orders::Cancel.call(order: cancelled, by: @staff, as: :staff, reason_code: "buyer_request")
    no_address = sticker_order(address: false)

    outcomes = [ held, cancelled, no_address ].map { |order| send_order(Order.find(order.id)) }

    assert_equal %i[skipped skipped skipped], outcomes.map(&:status)
    assert_equal [ "No longer waiting.", "No longer waiting.", "No shipping address." ], outcomes.map(&:reason)
    assert_empty @theseus.requests
  end

  test "a paid purchase is never sent, whatever its status" do
    order = order_for(@buyer, prize: "tshirt", address: true)

    assert_predicate send_order(order), :skipped?
    assert_empty @theseus.requests
  end

  test "an outage is a systemic failure that leaves the order requested" do
    @theseus.on_post { |_request, _fake| [ 503, { "error" => "down" } ] }
    outcome = send_order

    assert_predicate outcome, :systemic?
    assert_equal "server_error", outcome.error_code
    assert_predicate @order.reload, :requested?
  end

  test "someone who is not an admin cannot send: the order is not marked, and a letter is already queued so the next try settles it" do
    outcome = Orders::SendToTheseus.call(order: @order, by: @buyer)

    assert_predicate outcome, :failed?
    assert_equal "not_marked", outcome.error_code
    assert_predicate @order.reload, :requested?
    assert_equal 1, @theseus.letters.size
    assert_predicate send_order, :already_there?
    assert_predicate @order.reload, :fulfilled?
  end

  test "the address and the phone number are in no log line, history note or audit row" do
    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)
    Rails.logger.broadcast_to(logger)
    send_order
    Rails.logger.stop_broadcasting_to(logger)

    text = [ log.string, @order.events.pluck(:note).join, AdminAuditEvent.all.map { |event| event.metadata.to_json }.join ].join
    [ "1 Example Street", "+15555550123", "Exampleville", "pat@example.com" ].each { |secret| refute_includes text, secret }
  end
end
