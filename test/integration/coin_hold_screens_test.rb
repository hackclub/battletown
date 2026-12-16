require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/coins_helper"
require_relative "../support/ships_test_support"

# What the player sees while coins wait for the boss (Coins::Hold, flag `coin_hold`): the ship page, the dashboard coin tag, the Armoury, the approval DM
# and email, the prize plan, the progress line. Flag off, or nothing held, every one of them is exactly as it was.
class CoinHoldScreensTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include CoinsHelper
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  APPROVED_AT = Time.utc(2026, 11, 10, 12)

  setup do
    OmniAuth.config.test_mode = true
    Flipper.enable(:coin_hold)
    @user = build_user(created_on: D[1])
    @user.update_columns(onboarded_at: Time.utc(2026, 11, 1), onboarding_step: 4, hca_uid: "hold-screens-#{SecureRandom.hex(3)}", slack_id: "UHOLD#{SecureRandom.hex(3).upcase}", email: "hold-#{SecureRandom.hex(3)}@example.com")
    @boss = make_boss(name: "Gary", spawned_at: Time.utc(2026, 11, 1), hp: 100_000, hp_per_hour_milli: 1000)
    @project = make_project(@user)
    (1..3).each { |day| code(@user, D[day], HOUR, hackatime: @project.hackatime_links.first.hackatime_project) }
    @ship = Ships::Submit.call(project: @project, attributes: ship_attrs, submit: true, now: Time.utc(2026, 11, 4, 12))
    Ships::Approve.call(ship: @ship, reviewer: users(:onboarded), approved_seconds: @ship.coded_seconds, now: APPROVED_AT)
    @ship.reload
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  # The approval itself queued the notification (or it is queued here), once per ship.
  def approval_row(ship = @ship) = Notification.find_by(kind: "ship_approved", subject_id: ship.id) || Notifications::Outbox.enqueue(user: @user, kind: "ship_approved", subject_id: ship.id, key: "approved:#{ship.id}", now: APPROVED_AT)

  def message_for(ship = @ship)
    Notifications::Message.content(approval_row(ship), @user).text
  end

  test "the ship page says when the held coins arrive, and not before they are held" do
    sign_in_as @user
    get ship_path(@ship)
    assert_response :success
    assert_includes response.body, "31 coins arrive when Gary is defeated"

    @boss.update_columns(ended_at: Time.utc(2026, 11, 20), defeated_at: Time.utc(2026, 11, 20))
    Coins::Hold.release_boss(@boss.reload)
    get ship_path(@ship)
    assert_no_match(/arrive when/, response.body)
    assert_match(/31/, response.body)
  end

  test "the dashboard and the Armoury show the held coins apart from the balance" do
    sign_in_as @user
    get dashboard_path
    assert_select "[data-testid=held-coins]", text: /31 coins arrive when Gary is defeated/
    get shop_path
    assert_select "[data-testid=held-coins]", text: /31 coins arrive when Gary is defeated/
  end

  test "flag off and nothing held: no held line anywhere" do
    Flipper.disable(:coin_hold)
    ship = @ship
    CoinHold.delete_all
    sign_in_as @user
    get dashboard_path
    assert_select "[data-testid=held-coins]", 0
    get ship_path(ship)
    assert_no_match(/arrive when/, response.body)
  end

  test "the approval message says the coins arrive when the boss is defeated" do
    assert_includes message_for, "you earn 31 coins when Gary is defeated!"
    assert_not_includes message_for, "you earned"
  end

  test "the approval message is the old one once the coins are in the ledger" do
    @boss.update_columns(ended_at: Time.utc(2026, 11, 20), defeated_at: Time.utc(2026, 11, 20))
    Coins::Hold.release_boss(@boss.reload)
    assert_includes message_for, "and you earned 31 coins!"
  end

  test "the approval email carries the boss's name" do
    values = Notifications::Email::Content.build(approval_row, @user)
    assert_equal "Gary", values[:boss]
    assert_equal 31, values[:coins]
  end

  test "held coins count towards the prize plan and the progress line, apart from the balance" do
    assert_equal 0, Coins::Balance.total(@user)
    assert_equal 31, Coins::Hold.summary(@user).total
    assert_equal "Ship what you've built and, once it's approved and its boss is defeated, it turns into coins.", Dms::Progress.line(@user)
    Flipper.disable(:coin_hold)
    assert_equal "Ship what you've built and, once it's approved, it turns into coins.", Dms::Progress.line(@user)
  end
end
