require "test_helper"
require_relative "../../support/ships_test_support"

# Several ships on one local date, told apart by when their rows were recorded: a released ship's hours come back exactly once, and no row is ever on two ships.
class Ships::WindowSharedDateTest < ActiveSupport::TestCase
  include ShipsTestSupport

  DAY = Date.new(2026, 11, 10)

  setup do
    @user = users(:onboarded)
    @project = make_project(@user)
    @reviewer = users(:new_user)
  end

  def at(hour) = Time.utc(2026, 11, 10, hour)

  # `seconds` coded on `date`, credited at `time`.
  def credit(seconds, time, date: DAY)
    travel_to(time) { code(@user, date, seconds) }
  end

  def send_at(time) = travel_to(time) { submit_ship(@project) }

  def window = Ships::Window.call(@project)

  def total = HourEntry.where(user: @user).sum(:seconds)

  def waiting = Ship.where(project: @project, status: "submitted")

  # Nothing is lost and nothing is twice: the waiting ships and the window add up to every second coded.
  def assert_each_second_once
    assert_equal total, waiting.sum(:coded_seconds) + window.seconds
  end

  # Three ships on one day: A holds the first 2 hours, B the next hour, C the last hour.
  def three_ships
    credit(2 * HOUR, at(9))
    a = send_at(at(10))
    credit(HOUR, at(11))
    b = send_at(at(12))
    credit(HOUR, at(13))
    c = send_at(at(14))
    [ a, b, c ]
  end

  test "a same-day chain of three ships leaves only what came after the last one" do
    a, b, c = three_ships
    assert_equal [ 2 * HOUR, HOUR, HOUR ], [ a, b, c ].map(&:coded_seconds)
    assert_predicate window, :empty?
    credit(30 * 60, at(15))
    assert_equal 30 * 60, window.seconds
    assert_each_second_once
    d = send_at(at(16))
    assert_equal 30 * 60, d.coded_seconds
    assert_predicate window, :empty?
    assert_each_second_once
  end

  test "withdrawing the first of three frees exactly its hours, and the next ship takes only them" do
    a, = three_ships
    assert Ships::Withdraw.call(ship: a)
    assert_equal 2 * HOUR, window.seconds
    assert_each_second_once
    d = send_at(at(15))
    assert_equal 2 * HOUR, d.coded_seconds
    assert_predicate window, :empty?
    assert_each_second_once
    assert_equal [ HOUR, HOUR, 2 * HOUR ], waiting.pluck(:coded_seconds).sort
  end

  test "withdrawing the middle of three frees exactly its hour, and the next ship takes only it" do
    _, b, = three_ships
    assert Ships::Withdraw.call(ship: b)
    assert_equal HOUR, window.seconds
    assert_each_second_once
    d = send_at(at(15))
    assert_equal HOUR, d.coded_seconds
    assert_predicate window, :empty?
    assert_each_second_once
  end

  test "withdrawing the last of three frees its hour; withdrawing the middle then frees its own as well" do
    _, b, c = three_ships
    assert Ships::Withdraw.call(ship: c)
    assert_equal HOUR, window.seconds
    assert Ships::Withdraw.call(ship: b)
    assert_equal 2 * HOUR, window.seconds
    assert_each_second_once
  end

  test "sending back two of three frees both, once, and one ship takes them together" do
    a, b, = three_ships
    Ships::RequestChanges.call(ship: a, reviewer: @reviewer, todos: [ "Fix the demo" ])
    Ships::RequestChanges.call(ship: b, reviewer: @reviewer, todos: [ "Fix the demo" ])
    assert_equal 3 * HOUR, window.seconds
    assert_each_second_once
    d = send_at(at(15))
    assert_equal 3 * HOUR, d.coded_seconds
    assert_predicate window, :empty?
    assert_each_second_once
  end

  test "a ship sent back and sent again does not overlap the ships around it" do
    a, = three_ships
    Ships::RequestChanges.call(ship: a, reviewer: @reviewer, todos: [ "Fix the demo" ])
    fixed = send_at(at(15))
    assert_equal 2 * HOUR, fixed.coded_seconds
    # Now the second one is sent back too: its own hour comes back, and the fix ship's hours stay put.
    b = waiting.find_by!(coded_seconds: HOUR, submitted_at: at(12))
    Ships::RequestChanges.call(ship: b, reviewer: @reviewer, todos: [ "Fix the demo" ])
    assert_equal HOUR, window.seconds
    assert_each_second_once
    credit(HOUR, at(16))
    assert_equal 2 * HOUR, window.seconds
    assert_each_second_once
  end

  test "ships over several dates sharing their end dates free their hours without gaps" do
    credit(HOUR, at(8), date: DAY - 1)
    credit(HOUR, at(9))
    a = send_at(at(10))
    credit(HOUR, at(11))
    credit(HOUR, at(11), date: DAY + 1)
    b = send_at(at(12))
    credit(HOUR, at(13), date: DAY + 1)
    send_at(at(14))
    assert_equal [ 2 * HOUR, 2 * HOUR, HOUR ], waiting.order(:submitted_at).pluck(:coded_seconds)
    assert Ships::Withdraw.call(ship: a)
    assert_equal 2 * HOUR, window.seconds
    assert_each_second_once
    assert Ships::Withdraw.call(ship: b)
    assert_equal 4 * HOUR, window.seconds
    assert_each_second_once
  end

  test "hours spent on a rejected ship stay spent while the ships withdrawn with it come back" do
    a, = three_ships
    Ships::Reject.call(ship: a, reviewer: @reviewer, reason: "Not your own work")
    # Rejecting the project also withdraws its other waiting ships, so their two hours come back; the rejected ship's own two stay spent.
    assert_equal 2 * HOUR, window.seconds
    assert_equal total, a.reload.coded_seconds + window.seconds
  end

  test "first_on_project? can be true for two ships when the first ship is sent back and its hours go out again" do
    credit(2 * HOUR, at(9), date: DAY - 2)
    a = send_at(at(10))
    credit(2 * HOUR, at(11), date: DAY - 1)
    b = send_at(at(12))
    credit(2 * HOUR, at(13))
    c = send_at(at(14))
    assert_equal [ true, false, false ], [ a, b, c ].map { |ship| ship.reload.first_on_project? }
    Ships::RequestChanges.call(ship: a, reviewer: @reviewer, todos: [ "Fix the demo" ])
    first_when_b_is_approved = b.reload.first_on_project? # what Ships::Approve reads while the first ship is out for changes
    assert first_when_b_is_approved, "with the first ship released, the next one counts as first"
    d = send_at(at(15))
    assert_equal DAY - 2, d.window_start_date
    # FINDING: the fix ship starts before the second ship, so it counts as first too when it is approved: the first-ship coin deflation (which starts later)
    # is paid on both ships, though only one can be the project's first. (Today b only stops being first because d now ends before it starts.)
    assert_equal [ false, true ], [ b, d ].map { |ship| ship.reload.first_on_project? }
    config = Game::Config.current
    plain, first = [ false, true ].map { |flag| Coins::ShipPayout.call(approved_seconds: 15 * HOUR, coded_seconds_by_date: { DAY => 15 * HOUR }, first_ship: flag, config: config, deflating_dates: [ DAY ]).base_coins }
    puts "COIN-FINDING a 15 hour ship pays plain=#{plain} first=#{first} (#{config.first_ship_deflation_start_seconds / 3600.0}h vs #{config.deflation_start_seconds / 3600.0}h)"
    assert_operator first, :>, plain
  end
end
