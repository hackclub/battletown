require "test_helper"
require_relative "../../support/coins_helper"
require_relative "../../support/ships_test_support"

class Ships::ApproveTest < ActiveSupport::TestCase
  include CoinsHelper
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  NOW = Time.utc(2026, 11, 10, 12)

  setup do
    @user = build_user(created_on: D[1])
    @reviewer = users(:onboarded)
    @project = make_project(@user)
  end

  # A submitted ship over Nov 1 to Nov 3, one hour each day (streak days 1, 2, 3).
  def three_hour_ship(project = @project)
    (1..3).each { |day| code(@user, D[day], HOUR) }
    submit_ship(project)
  end

  def approve(ship, hours: nil, now: NOW)
    Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: Ships::Approve.seconds_from_hours(ship, hours), reduction_reason: (hours ? "Part of it was idle time" : nil), now: now)
  end

  def approve_with_message(ship, message) = Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, approval_message: message, now: NOW)

  def ledger = CoinTransaction.where(user_id: @user.id).order(:id)

  def events(name)
    captured = []
    subscriber = ActiveSupport::Notifications.subscribe(name) { |*args| captured << args.last }
    yield
    captured
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  test "approving credits base and streak bonus coins once and records the review" do
    ship = three_hour_ship
    result = nil
    payloads = events("ship_approved.battletown") { result = approve(ship) }

    assert result.approved?
    ship.reload
    assert_equal "approved", ship.status
    assert_equal 3 * HOUR, ship.approved_seconds
    assert_equal @reviewer, ship.reviewer
    assert_equal NOW, ship.reviewed_at
    assert_equal [ 30, 1 ], [ result.credit.base_coins, result.credit.bonus_coins ]
    assert_equal({ base: 30, bonus: 1, quests: 0, total: 31 }, ship.coin_breakdown)
    assert_equal [ "ship_approval", "streak_bonus" ], ledger.map(&:kind)
    assert_equal [ [ "Ship", ship.id ] ] * 2, ledger.map { |row| [ row.reference_type, row.reference_id ] }
    assert_equal 31, Coins::Balance.total(@user)
    assert_nil ship.payout_note
    assert_equal [ { ship_id: ship.id } ], payloads
  end

  test "a message to the player is stored stripped, with single line breaks kept and runs of blank lines squeezed" do
    ship = three_hour_ship
    approve_with_message(ship, "  i love this so much,\r\ngood work!  \n\n\n\n  see you next time\t\u0007 ")
    assert_equal "i love this so much,\ngood work!\n\nsee you next time", ship.reload.approval_message
  end

  [ nil, "", "   \n\n  " ].each do |blank|
    test "no message (#{blank.inspect}) stores nil and approves exactly as before" do
      ship = three_hour_ship
      result = approve_with_message(ship, blank)
      assert result.approved?
      assert_nil ship.reload.approval_message
      assert_equal 31, Coins::Balance.total(@user)
    end
  end

  test "a message over the limit is refused with nothing changed, and one exactly at the limit is kept" do
    ship = three_hour_ship
    error = assert_raises(Ships::Approve::Invalid) { approve_with_message(ship, "x" * (Ship::APPROVAL_MESSAGE_MAX + 1)) }
    assert_match(/up to #{Ship::APPROVAL_MESSAGE_MAX} characters/, error.message)
    assert_equal "submitted", ship.reload.status
    assert_empty ledger
    assert approve_with_message(ship, "y" * Ship::APPROVAL_MESSAGE_MAX).approved?
    assert_equal Ship::APPROVAL_MESSAGE_MAX, ship.reload.approval_message.length
  end

  def approve_with_next_time(ship, text) = Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, next_time_todos: text, now: NOW)

  test "changes for next time are stored one to-do a line, markers and blanks dropped, duplicates once, and the ship is approved and paid as ever" do
    ship = three_hour_ship
    result = approve_with_next_time(ship, "- Move the playable link to a GitHub release\r\n\n  1. Add a README  \n* move the playable link to a github release\nTwo\u2028lines")
    assert result.approved?
    assert_equal [ "Move the playable link to a GitHub release", "Add a README", "Two\nlines" ], ship.reload.next_time_todos
    assert_equal 31, Coins::Balance.total(@user)
    assert_nil ship.approval_message, "the message to the player is a separate thing"
  end

  [ nil, "", " \n - \n" ].each do |blank|
    test "no changes for next time (#{blank.inspect}) stores an empty list" do
      ship = three_hour_ship
      assert approve_with_next_time(ship, blank).approved?
      assert_equal [], ship.reload.next_time_todos
    end
  end

  test "more than the to-do limit, or a list over the character limit, is refused with nothing changed" do
    ship = three_hour_ship
    error = assert_raises(Ships::Approve::Invalid) { approve_with_next_time(ship, (1..(Ship::TODO_MAX + 1)).map { |n| "Thing #{n}" }.join("\n")) }
    assert_match(/up to #{Ship::TODO_MAX} things for next time/, error.message)
    error = assert_raises(Ships::Approve::Invalid) { approve_with_next_time(ship, [ "a" * 1500, "b" * 1500, "c" * 1500 ].join("\n")) }
    assert_match(/up to #{Ship::CHANGES_MAX} characters/, error.message)
    assert_equal "submitted", ship.reload.status
    assert_empty ledger
  end

  test "the database refuses next-time to-dos on a ship that is not approved" do
    ship = three_hour_ship
    assert_raises(ActiveRecord::StatementInvalid) { ship.update_columns(next_time_todos: [ "x" ]) }
  end

  test "the database refuses a message on a ship that is not approved" do
    ship = three_hour_ship
    assert_raises(ActiveRecord::StatementInvalid) { ship.update_columns(approval_message: "hello") }
  end

  test "approving again (a double click or a second admin) changes and credits nothing" do
    ship = three_hour_ship
    stale = Ship.find(ship.id) # a page that was loaded before the first click
    approve(ship)
    payloads = events("ship_approved.battletown") { assert approve(stale).unavailable? }
    assert_empty payloads
    assert_equal 2, ledger.count
    assert_equal 31, Coins::Balance.total(@user)
    assert_equal "approved", ship.reload.status
  end

  test "a lowered approval pays for fewer hours and approved hours are what is stored" do
    ship = three_hour_ship
    approve(ship, hours: "2")
    assert_equal 2 * HOUR, ship.reload.approved_seconds
    assert_equal 20, ship.coin_breakdown[:base]
    assert_equal "Part of it was idle time", ship.approved_hours_reason
  end

  test "lowering the hours needs a reason, and all the hours keep none" do
    ship = three_hour_ship
    error = assert_raises(Ships::Approve::Invalid) { Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: 2 * HOUR, now: NOW) }
    assert_match(/why/, error.message)
    assert_equal "submitted", ship.reload.status
    Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds, reduction_reason: "ignored", now: NOW)
    assert_nil ship.reload.approved_hours_reason
  end

  test "a cut as small as a rounding still needs a reason, since the Unified YSWS justification states one" do
    code(@user, D[1], 972) # 0.27 hours, approved in steps of 36 seconds
    ship = submit_ship(@project)
    assert_raises(Ships::Approve::Invalid) { Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds - 36, now: NOW) }
    assert_equal "submitted", ship.reload.status
    Ships::Approve.call(ship: ship, reviewer: @reviewer, approved_seconds: ship.coded_seconds - 36, reduction_reason: "Eleven minutes were idle.", now: NOW)
    assert_equal "Eleven minutes were idle.", ship.reload.approved_hours_reason
  end

  test "approved hours are bounded: above zero, a step multiple, and never above the coded time" do
    ship = three_hour_ship
    [ "0", "-1", "3.25", "3.0001", "1.1", "0.1", "abc", "1,5" ].each do |text|
      assert_raises(Ships::Approve::Invalid, text) { approve(ship, hours: text) }
    end
    assert_equal 0, ledger.count
    assert_equal "submitted", ship.reload.status
    assert_equal 2700, Ships::Approve.seconds_from_hours(ship, "0.75")
  end

  test "a ship shorter than a few steps is approved in finer steps, so the reviewer can lower it" do
    code(@user, D[1], 972) # 0.27 hours: one 0.25 hour step would leave nothing to choose
    ship = submit_ship(@project)
    assert_equal 36, Ships::Config.current.step_seconds_for(ship.coded_seconds)
    assert_equal 360, Ships::Approve.seconds_from_hours(ship, "0.1")
    [ "0.105", "0.2699" ].each { |text| assert_raises(Ships::Approve::Invalid, text) { approve(ship, hours: text) } }
    approve(ship, hours: "0.1")
    assert_equal 360, ship.reload.approved_seconds
  end

  test "the step stays the configured one for ships long enough to have ten of them" do
    config = Ships::Config.current
    assert_equal 900, config.step_seconds
    [ 3, 16, 30 ].each { |hours| assert_equal 900, config.step_seconds_for(hours * HOUR), "#{hours} hours" }
    assert_equal [ 36, 180, 360, 360 ], [ 0.27, 0.5, 1, 2 ].map { |hours| config.step_seconds_for((hours * HOUR).to_i) }
  end

  test "hours text with an exponent or an absurd length is refused at once, not computed" do
    ship = three_hour_ship
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    [ "1e100000000", "1E9", "1" * 400, "9." + "9" * 300, "0x10", "1_0", " 1e5 " ].each do |text|
      assert_raises(Ships::Approve::Invalid, text) { Ships::Approve.seconds_from_hours(ship, text) }
    end
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1
    assert_equal 5400, Ships::Approve.seconds_from_hours(ship, " 1.5 ")
  end

  test "the whole coded time may be approved even when it is not a step multiple" do
    code(@user, D[1], 3777)
    ship = submit_ship(@project)
    assert_equal 3777, ship.coded_seconds
    approve(ship)
    assert_equal 3777, ship.reload.approved_seconds
  end

  test "the database also refuses approved seconds above the coded time" do
    ship = three_hour_ship
    assert_raises(ActiveRecord::StatementInvalid) do
      ActiveRecord::Base.transaction(requires_new: true) do
        ship.update_columns(status: "approved", approved_seconds: ship.coded_seconds + 1, reviewed_at: NOW)
      end
    end
  end

  test "an unverified user gets the coins credited (they stay locked in the shop task, not here)" do
    assert @user.verification_needs_submission?
    approve(three_hour_ship)
    assert_equal 31, Coins::Balance.total(@user)
  end

  test "a project's first ship keeps the full rate to 10 hours" do
    (1..2).each { |day| code(@user, D[day], 4 * HOUR) }
    ship = submit_ship(@project)
    assert ship.first_on_project?
    assert_equal 8 * 10, approve(ship).credit.base_coins
  end

  test "a later ship eases from the full rate at 5 hours since the previous ship to 8 an hour at 6" do
    code(@user, D[1], 2 * HOUR)
    approve(submit_ship(@project))
    (5..6).each { |day| code(@user, D[day], 3 * HOUR) }
    second = submit_ship(@project)
    assert_not second.first_on_project?
    # 5 hours at 10, the hour that eases from 10 to 8 (9 on average): 59 coins
    assert_equal 59, approve(second).credit.base_coins
  end

  test "streak days still inside the grace period earn no bonus: reported before and after, and noted on the ship" do
    ship = three_hour_ship
    now = Time.utc(2026, 11, 3, 12) # Nov 3 settles at Nov 4 06:00
    assert_equal [ D[3] ], Ships::Approve.unsettled_dates(ship, now: now)
    assert_empty Ships::Approve.unsettled_dates(ship, now: NOW)

    result = approve(ship, now: now)
    assert_equal [ D[3] ], result.unsettled_dates
    assert_equal 30, result.credit.base_coins
    assert_match(/2026-11-03/, ship.reload.payout_note)
    assert_match(/not final/, ship.payout_note)
  end

  test "the preview counts a day as settled when its row exists, as the payout does, even if the new zone's clock says not yet" do
    ship = three_hour_ship
    moment = Time.utc(2026, 11, 4, 6, 30) # Nov 3 settled for UTC at 06:00; Los Angeles is still on the evening of Nov 3
    Game::Settle.call(@user, through: moment)
    @user.update_columns(time_zone: "America/Los_Angeles")

    assert_empty Ships::Approve.unsettled_dates(ship.reload, now: moment)
    result = approve(ship, now: moment)
    assert_empty result.unsettled_dates
    assert_equal 1, result.credit.bonus_coins
  end

  # Ships::Submit and Project#discard! hold the user's row and then write ship rows; taking the ship first here could deadlock.
  test "approval locks the user's row before the ship's" do
    ship = three_hour_ship
    Game::Settle.call(@user, through: NOW)
    locks = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      locks << payload[:sql][/FROM "(\w+)"/, 1] if payload[:sql].include?("FOR UPDATE")
    end
    approve(ship)
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_equal "users", locks.first
    assert_includes locks, "ships"
  end

  test "the payout follows the ship's snapshot, not the live ledger or the current links" do
    ship = three_hour_ship
    @project.hackatime_links.destroy_all
    HourEntry.where(user_id: @user.id).delete_all
    result = approve(ship)
    assert_equal 30, result.credit.base_coins
  end

  test "a failure after the credit rolls the credit back with the status change" do
    ship = three_hour_ship
    ship.define_singleton_method(:update!) { |*| raise ActiveRecord::RecordInvalid }
    assert_raises(ActiveRecord::RecordInvalid) { approve(ship) }
    assert_equal 0, ledger.count
    assert_equal "submitted", ship.reload.status
  end

  test "a withdrawn ship cannot be approved" do
    ship = three_hour_ship
    Ships::Withdraw.call(ship: ship)
    assert approve(Ship.find(ship.id)).unavailable?
    assert_equal 0, ledger.count
  end

  test "rejecting records the reason, credits nothing and emits the event with the ship id only" do
    ship = three_hour_ship
    reason = Ships::Reject.reason_from(preset: Ships::Config.current.reject_reasons.first, note: "Make the repo public.")
    result = nil
    payloads = events("ship_rejected.battletown") { result = Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: reason) }

    assert result.rejected?
    ship.reload
    assert_equal "rejected", ship.status
    assert_equal reason, ship.rejection_reason
    assert_equal @reviewer, ship.reviewer
    assert_equal 0, ledger.count
    assert_equal [ { ship_id: ship.id } ], payloads
    assert_equal :unavailable, Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: "again").status
  end

  test "staff cannot approve or reject their own ship, and nothing changes" do
    ship = three_hour_ship
    error = assert_raises(Ships::Approve::OwnShip) { Ships::Approve.call(ship: ship, reviewer: @user, approved_seconds: ship.coded_seconds, now: NOW) }
    assert_kind_of Ships::Approve::Invalid, error
    assert_match(/own ship/, error.message)
    assert_raises(Ships::Reject::OwnShip) { Ships::Reject.call(ship: ship, reviewer: @user, reason: "Not good enough", now: NOW) }
    assert_kind_of Ships::Reject::Invalid, Ships::Reject::OwnShip.new

    assert_equal "submitted", ship.reload.status
    assert_nil ship.reviewer
    assert_equal 0, ledger.count
  end

  test "a rejection reason is a preset and/or free text of at most 1000 characters" do
    preset = Ships::Config.current.reject_reasons.first
    assert_equal preset, Ships::Reject.reason_from(preset: preset, note: "")
    assert_equal "Hello", Ships::Reject.reason_from(preset: "", note: " Hello ")
    assert_equal "Hello", Ships::Reject.reason_from(preset: "not a preset", note: "Hello"), "an unknown preset is ignored"
    assert_raises(Ships::Reject::Invalid) { Ships::Reject.reason_from(preset: "", note: "  ") }
    assert_raises(Ships::Reject::Invalid) { Ships::Reject.reason_from(preset: "", note: "x" * 1001) }
    assert_raises(Ships::Reject::Invalid) { Ships::Reject.reason_from(preset: preset, note: "x" * 1000) }
    assert_equal 1000, Ships::Reject.reason_from(preset: "", note: "x" * 1000).length
  end

  test "events carry ids only, never a name or an email" do
    @user.update_columns(display_name: "Secret Person", email: "secret@example.com")
    ship = three_hour_ship
    payloads = events("ship_approved.battletown") { approve(ship) }
    assert_equal [ :ship_id ], payloads.first.keys
    assert_not_includes payloads.to_s, "Secret"
    assert_not_includes payloads.to_s, "secret@example.com"
  end
end
