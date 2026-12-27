require "test_helper"
require_relative "../../support/theseus_stub_helper"

# "Send all letter mail to Theseus": every waiting free sticker with an address, one letter each; refusals listed and left; a problem that would hit
# every order stops the run; the time limit; one audit row for the run.
class Orders::TheseusBatchTest < ActiveSupport::TestCase
  include TheseusStubHelper

  setup do
    setup_orders_world
    @a = sticker_order
    @b = sticker_order
    @c = sticker_order
  end

  teardown { teardown_orders_world }

  def run_batch(**options) = Orders::TheseusBatch.call(by: @staff, **options)

  test "sends every waiting sticker as its own letter, oldest first, and marks each fulfilled" do
    summary = run_batch

    assert_equal [ 3, 0, 0, 0, nil ], [ summary.sent, summary.already_there, summary.skipped, summary.failed, summary.stopped_because ]
    assert_equal [ @a.id, @b.id, @c.id ], @theseus.letters.map { |letter| letter[:body]["metadata"]["battletown_order_id"] }
    assert_equal %w[fulfilled] * 3, [ @a, @b, @c ].map { |order| order.reload.status }
    assert_equal 0, summary.left
  end

  test "writes one audit row for the run with counts only" do
    run_batch

    audit = AdminAuditEvent.where(action: "orders_sent_to_theseus").sole
    assert_equal @staff.id, audit.actor_id
    assert_equal({ "sent" => 3, "already_there" => 0, "skipped" => 0, "failed" => 0, "left" => 0, "stopped" => nil }, audit.metadata)
    assert_equal 3, AdminAuditEvent.where(action: "order_fulfilled").count
  end

  test "an order Theseus cannot take is listed with its reason and left requested, and the others still go" do
    bad = sticker_order(postal_code: "")
    summary = run_batch

    assert_equal [ 3, 1 ], [ summary.sent, summary.failed ]
    failure = summary.failures.sole
    assert_equal [ bad.id, "address_incomplete" ], [ failure.order_id, failure.error_code ]
    assert_match(/missing: postal code/, failure.reason)
    assert_predicate bad.reload, :requested?
  end

  test "left counts what is still waiting to be tried, not the orders that were refused" do
    sticker_order(state: "")
    sticker_order(state: "")

    summary = run_batch

    assert_equal [ 3, 2, 0 ], [ summary.sent, summary.failed, summary.left ]
    assert_equal 2, Order.letter_mail_ready.count, "the two refused orders are still ready to be tried, but they are not 'left'"
  end

  test "an order Theseus refuses after the local check passes is listed too, and costs one request" do
    @theseus.on_post { |_request, _fake| [ 422, { "error" => "Validation failed", "details" => [ "Country can't be blank" ] } ] }
    summary = run_batch

    assert_equal [ 2, 1 ], [ summary.sent, summary.failed ]
    assert_equal [ "refused", "Country can't be blank" ], [ summary.failures.sole.error_code, summary.failures.sole.reason ]
  end

  test "a refused order is tried again on the next press, and sent once its address is fixed" do
    bad = sticker_order(postal_code: "")
    run_batch
    bad.address.update!(postal_code: "00000")
    summary = run_batch

    assert_equal [ 1, 0 ], [ summary.sent, summary.failed ]
    assert_predicate bad.reload, :fulfilled?
  end

  test "orders Theseus would refuse for a missing state cost no request, so they do not take up the time limit" do
    10.times { sticker_order(state: "") }
    posts_before = @theseus.posts.size
    summary = run_batch

    assert_equal [ 3, 10, nil ], [ summary.sent, summary.failed, summary.stopped_because ]
    assert_equal posts_before + 3, @theseus.posts.size
  end

  test "an unexpected error in the run keeps what was sent, says so and still writes the audit row" do
    summary = nil
    calls = 0
    real = Order.method(:find_by)
    boom = lambda do |*args, **kwargs|
      calls += 1
      raise ActiveRecord::ConnectionNotEstablished if calls == 3

      real.call(*args, **kwargs)
    end
    stub_method(Order, :find_by, boom) { summary = run_batch }

    assert_equal [ 2, "unexpected", 1 ], [ summary.sent, summary.stopped_because, summary.left ]
    assert_equal "unexpected", AdminAuditEvent.where(action: "orders_sent_to_theseus").sole.metadata["stopped"]
  end
end
