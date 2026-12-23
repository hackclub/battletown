require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"

# Terra's milestone bonus: 15 coins, once, at 10 approved hours, for people on Terra's own list.
class YswsImport::MilestoneTest < ActiveSupport::TestCase
  include CoinsHelper
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  NOW = Time.utc(2026, 11, 10, 12)

  setup do
    Flipper.enable(:terra_path)
    Flipper.enable(:terra_bonus)
    @user = build_user(created_on: D[1])
    @user.update_columns(email: "Mira.K@Example.com")
    @reviewer = users(:onboarded)
    @project = make_project(@user)
  end

  def list!(email = "mira.k@example.com") = YswsParticipant.create!(ysws: "terra", email_digest: YswsParticipant.digest(email))

  # One ship of `hours` approved hours (4 hours coded a day).
  def approved_ship(hours, user: @user, project: @project, from: 1)
    days = (hours / 4.0).ceil
    name = project.hackatime_links.first.hackatime_project
    days.times { |i| code(user, D[from + i], [ 4 * HOUR, hours * HOUR - i * 4 * HOUR ].min, hackatime: name) }
    ship = submit_ship(project)
    Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, reduction_reason: "Fewer hours", now: NOW)
    ship.reload
  end

  def milestone_rows(user = @user) = CoinTransaction.where(user_id: user.id, kind: "ysws_milestone")

  test "approving the ship that reaches 10 hours pays 15 coins once, as its own row, referencing that ship" do
    list!
    ship = approved_ship(10)

    row = milestone_rows.sole
    assert_equal 15, row.amount
    assert_equal "ysws_milestone:terra:#{@user.id}", row.idempotency_key
    assert_equal "From Terra: 10 hours shipped", row.note
    assert_equal [ "Ship", ship.id ], [ row.reference_type, row.reference_id ]
    ActiveSupport::Notifications.instrument("ship_approved.battletown", ship_id: ship.id) # a duplicate event
    assert_equal 1, milestone_rows.count
  end

  test "nothing is paid below 10 approved hours, and the second ship that crosses the line pays" do
    list!
    approved_ship(6)
    assert_equal 0, milestone_rows.count
    project2 = make_project(@user, name: "Two", hackatime: "two")
    (6..8).each { |day| code(@user, D[day], 4 * HOUR, hackatime: "two") }
    second = submit_ship(project2)
    Ships::Approve.call(ship: second, reviewer: @reviewer, approved_seconds: second.coded_seconds, reduction_reason: "Fewer hours", now: NOW)
    assert_equal 15, milestone_rows.sole.amount
    assert_equal second.id, milestone_rows.sole.reference_id
  end

  test "someone not on the list is never paid, and an email that differs is not on it" do
    list!("someone.else@example.com")
    approved_ship(10)
    assert_equal 0, milestone_rows.count
    assert_equal :not_listed, YswsImport::Milestone::Pay.call(@user).status
  end

  test "until a list is loaded nobody is eligible" do
    approved_ship(10)
    assert_equal 0, YswsImport::Milestone::PayPending.scan.scanned
    assert_equal 0, milestone_rows.count
  end

  test "the flag off pays nothing, by the handler or the scan; turning it on lets the scan catch up" do
    Flipper.disable(:terra_bonus)
    list!
    approved_ship(10)
    assert_equal :disabled, YswsImport::Milestone::Pay.call(@user).status
    assert_equal 0, YswsImport::Milestone::PayPending.scan.scanned
    assert_equal 0, milestone_rows.count
    Flipper.enable(:terra_bonus)
    assert_equal 1, YswsImport::Milestone::PayPending.scan.paid
    assert_equal 1, milestone_rows.count
  end

  test "the scan pays people already past the line when the list arrives, and does so once" do
    approved_ship(12)
    assert_equal 0, milestone_rows.count
    list!
    first = YswsImport::Milestone::PayPending.scan
    assert_equal [ 1, 1 ], [ first.scanned, first.paid ]
    again = YswsImport::Milestone::PayPending.scan
    assert_equal [ 0, 0 ], [ again.scanned, again.paid ]
    assert_equal 1, milestone_rows.count
    assert_equal 15, milestone_rows.sum(:amount)
  end

  test "the scan does not pay someone below the line, or a person who is not on the list" do
    list!
    approved_ship(5)
    other = build_user(created_on: D[1])
    other.update_columns(email: "nolist@example.com")
    approved_ship(10, user: other, project: make_project(other))
    assert_equal [ 0, 0 ], YswsImport::Milestone::PayPending.scan.to_h.values
  end

  test "replacing the list never takes the bonus back, and a person dropped from it is not paid again or later" do
    list!
    approved_ship(10)
    YswsImport::ParticipantList.load("terra", "somebody.new@example.com", mode: :replace)
    assert_equal 1, milestone_rows.count
    assert_equal 15, milestone_rows.sole.amount
    assert_equal 0, YswsImport::Milestone::PayPending.scan.paid
    assert_equal 1, milestone_rows.count
  end

  test "a failing handler never breaks the approval, and the scan pays what it missed" do
    list!
    original = YswsImport::Milestone::Pay.method(:call)
    begin
      YswsImport::Milestone::Pay.define_singleton_method(:call) { |*| raise "boom" }
      approved_ship(10)
    ensure
      YswsImport::Milestone::Pay.define_singleton_method(:call, original)
    end
    assert_equal 0, milestone_rows.count
    assert_equal 10 * HOUR, Ship.where(user_id: @user.id, status: "approved").sum(:approved_seconds)
    assert_equal 1, YswsImport::Milestone::PayPending.scan.paid
    assert_equal 1, milestone_rows.count
  end

  test "the status for a screen: nil off the list, else coins, hours needed, hours done (capped) and paid" do
    assert_nil YswsImport::Milestone::Status.for(@user)
    list!
    approved_ship(4)
    status = YswsImport::Milestone::Status.for(@user)
    assert_equal [ 15, 10, 4.0, false ], [ status.coins, status.hours_needed, status.hours_done, status.paid ]
    approved_ship(8, project: make_project(@user, name: "Two", hackatime: "two"), from: 6)
    done = YswsImport::Milestone::Status.for(@user)
    assert_equal [ 10.0, true ], [ done.hours_done, done.paid ], "12 approved hours show as 10 of 10"
    assert_nil YswsImport::Milestone::Status.for(nil)
  end

  test "the ledger accepts the new kind and its sign rule, and refuses a negative one" do
    assert_includes CoinTransaction::CREDIT_KINDS, "ysws_milestone"
    assert_raises(ArgumentError) { Coins::Ledger.debit(user: @user, amount: 1, kind: "ysws_milestone", idempotency_key: "x") }
    assert_raises(ActiveRecord::StatementInvalid) do
      ActiveRecord::Base.transaction(requires_new: true) do
        ActiveRecord::Base.connection.execute("INSERT INTO coin_transactions (user_id, amount, kind, idempotency_key, created_at) VALUES (#{@user.id}, -5, 'ysws_milestone', 'neg', now())")
      end
    end
    ActiveRecord::Base.connection.execute("INSERT INTO coin_transactions (user_id, amount, kind, idempotency_key, created_at) VALUES (#{@user.id}, 5, 'ysws_milestone', 'pos', now())")
  end

  test "Terra's import bonus is 0 and Crescent's is still 5" do
    assert_equal 0, YswsImport::Program.find("terra").bonus_coins
    assert_equal 5, YswsImport::Program.find("crescent").bonus_coins
  end
end
