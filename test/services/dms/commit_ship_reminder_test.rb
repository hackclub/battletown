require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"
require_relative "../../support/ships_test_support"
require Rails.root.join("db/migrate/20261209171000_seed_commit_and_ship_dms")

# Dms::CommitShipReminder: each NextStep result maps to the right offer or to nothing, the subject keys stop repeats within one situation, and the commit DM
# skips players whose commits are tracked automatically. NextStep and Github::Commits are stubbed: no network, no Hackatime.
class Dms::CommitShipReminderTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper
  include ShipsTestSupport

  H = 3600
  NOON = Time.utc(2026, 12, 9, 12, 0)
  SEEDED = SeedCommitAndShipDms::MESSAGES

  setup do
    @user = create_user(prize_key: "tshirt")
    @project = make_project(@user)
    SEEDED.each do |message|
      create_dm(key: message[:key], variants: message[:variants].map { |label, body| { label: label, body: body, buttons: message[:buttons] } },
                trigger: "after_sync", cooldown_hours: message[:cooldown], preference_kind: "ship_reminder", counts_toward_caps: message[:counts_toward_caps])
    end
    travel_to NOON
  end

  teardown { travel_back }

  def result(step, uncommitted: 0, window: 0, known: true)
    Dashboard::NextStep::Result.new(step: step, window_seconds: window, uncommitted_seconds: uncommitted, goal_seconds: 3600, today_seconds: 0, commit_known: known)
  end

  # Runs the reminder with the dashboard's decision fixed to `outcome` and GitHub answering `status` for the commit lookup.
  def remind(outcome, status: :no_connection, user: @user, now: Time.current)
    lookup = Github::Result.new(status: status, commits: [], repo: nil)
    sent = nil
    stub_method(Dashboard::NextStep, :for_user, ->(*, **) { outcome }) do
      stub_method(Github::Commits, :since, ->(**) { lookup }) { sent = Dms::CommitShipReminder.call(user, now: now) }
    end
    sent
  end

  def key_of(send) = send&.dm_message&.key

  test "commit maps to the commit reminder, ship and commit_and_ship to the ship reminder" do
    assert_equal "commit_reminder", key_of(remind(result(:commit, uncommitted: 2 * H)))
    DmSend.delete_all # one DM a day: the caps would hold the next one back
    assert_equal "ship_reminder_dm", key_of(remind(result(:ship, window: 5 * H)))
    DmSend.delete_all
    assert_equal "ship_reminder_dm", key_of(remind(result(:commit_and_ship, window: 5 * H, uncommitted: H)))
  end

  test "the ship reminder is not held back by the global caps after a commit DM" do
    assert_equal "commit_reminder", key_of(remind(result(:commit, uncommitted: 2 * H), now: NOON - 10.minutes))
    assert_equal 1, DmSend.count # the daily cap (one a day) is now reached
    assert_equal "ship_reminder_dm", key_of(remind(result(:ship, window: 6 * H)))
  end

  test "every other step offers nothing" do
    %i[link guide rejected fix open_ship done keep_working].each do |step|
      assert_nil remind(result(step, window: 5 * H, uncommitted: 2 * H)), step.to_s
    end
    assert_empty DmSend.all
  end

  test "an uncertain result (GitHub could not say) offers nothing" do
    assert_nil remind(result(:commit, uncommitted: 0, known: false))
    assert_nil remind(result(:ship, window: 5 * H, known: false))
    assert_empty DmSend.all
  end

  test "a player with no active project offers nothing" do
    @project.update_columns(active: false)
    assert_nil remind(result(:ship, window: 5 * H))
  end

  test "the copy is filled in from the numbers, with the project and prize" do
    commit = remind(result(:commit, uncommitted: H + 20 * 60))
    text = Dms::Content.for_send(commit).text
    assert_includes text, "1 hour 20 minutes"
    assert_includes text, "Space Farm"

    DmSend.delete_all
    ship = remind(result(:commit_and_ship, window: 5 * H, uncommitted: H))
    text = Dms::Content.for_send(ship).text
    assert_includes text, "5 hours"
    assert_includes text, "Commit your latest work first."
    assert_includes text, "*#{Prize.find('tshirt').name}*"
  end

  test "a player with no prize still gets a whole message" do
    @user.update_columns(prize_key: nil)
    text = Dms::Content.for_send(remind(result(:ship, window: 5 * H))).text
    assert_includes text, "Space Farm"
    assert_not_includes text, "closer to your"
  end

  test "the commit button opens the dashboard with the commit pop-up open, the ship button the ship form, both through the tracked link" do
    commit = remind(result(:commit, uncommitted: 2 * H))
    DmSend.delete_all
    ship = remind(result(:ship, window: 5 * H))
    assert_equal "#{Notifications::Links.base}/dashboard?commit=1", Dms::Content.link_target(commit, 0)
    assert_equal Notifications::Links.ship_form(@project.id), Dms::Content.link_target(ship, 0)
    assert_equal "/projects/#{@project.id}/ships/new", URI.parse(Dms::Content.link_target(ship, 0)).path
    [ commit, ship ].each do |send|
      button = Dms::Content.for_send(send).blocks.last[:elements].sole
      assert_equal Notifications::Links.dm_click(send.token, 0), button[:url]
    end
  end

  # --- subject keys ---

  test "the same uncommitted stretch is offered once, however many syncs see it" do
    first = remind(result(:commit, uncommitted: 2 * H))
    assert first
    assert_equal "commit:#{@project.id}:0:0", first.subject_key
    travel_to NOON + 25.hours
    assert_nil remind(result(:commit, uncommitted: 3 * H)) # past the cooldown and the daily cap, still the same stretch
    assert_equal 1, DmSend.count
  end

  test "pressing I've committed starts a new stretch, so a later reminder is possible after the cooldown" do
    remind(result(:commit, uncommitted: 2 * H))
    pressed = NOON + 1.hour
    CommitSkip.create!(user: @user, project: @project, kind: "committed", created_at: pressed)
    travel_to NOON + 25.hours
    again = remind(result(:commit, uncommitted: 2 * H))
    assert_equal "commit:#{@project.id}:0:#{pressed.to_i}", again.subject_key
  end

  test "the cooldown still holds back a new stretch inside 6 hours" do
    remind(result(:commit, uncommitted: 2 * H))
    CommitSkip.create!(user: @user, project: @project, kind: "committed", created_at: NOON + 1.hour)
    travel_to NOON + 3.hours
    assert_nil remind(result(:commit, uncommitted: 2 * H))
  end

  test "the same ship window is offered once, a new counted ship opens a new one" do
    first = remind(result(:ship, window: 5 * H))
    assert_equal "ship:#{@project.id}:0", first.subject_key
    travel_to NOON + 25.hours
    assert_nil remind(result(:ship, window: 6 * H)) # past the 24 hour cooldown, same window

    insert_ship_sql!(raw_ship_values(@user, @project, status: "submitted"))
    shipped = Ship.where(user_id: @user.id).sole
    travel_to NOON + 50.hours
    again = remind(result(:ship, window: 5 * H))
    assert_equal "ship:#{@project.id}:#{shipped.id}", again.subject_key
  end

  # --- automatic commit tracking ---

  test "a player whose commits are found on GitHub gets no commit reminder, but still gets the ship reminder" do
    assert_nil remind(result(:commit, uncommitted: 2 * H), status: :ok)
    assert_nil remind(result(:commit, uncommitted: 2 * H), status: :error)
    assert_equal "ship_reminder_dm", key_of(remind(result(:commit_and_ship, window: 5 * H, uncommitted: H), status: :ok))
  end

  test "every player without automatic tracking gets the commit reminder" do
    %i[no_connection no_repo not_github not_found off].each do |status|
      DmSend.delete_all
      assert_equal "commit_reminder", key_of(remind(result(:commit, uncommitted: 2 * H), status: status)), status.to_s
    end
  end

  test "a player who opted out of GitHub gets the commit reminder even when the lookup would answer" do
    @user.update_columns(github_opt_out_at: Time.current)
    assert_equal "commit_reminder", key_of(remind(result(:commit, uncommitted: 2 * H), status: :ok))
  end

  # --- switched off, and the migration ---

  test "switched-off messages offer nothing" do
    DmMessage.update_all(enabled: false)
    assert_nil remind(result(:commit, uncommitted: 2 * H))
    assert_nil remind(result(:ship, window: 5 * H))
    assert_empty DmSend.all
  end

  test "the migration seeds both messages switched off with two variants each and a link button" do
    DmMessage.where(key: SEEDED.map { |m| m[:key] }).destroy_all
    ActiveRecord::Migration.suppress_messages do
      2.times { SeedCommitAndShipDms.new.up } # safe twice
    end
    SEEDED.each do |seed|
      message = DmMessage.find_by!(key: seed[:key])
      assert_not message.enabled?
      assert_equal 2, message.variants.count
      assert_equal seed[:cooldown], message.cooldown_hours
      assert message.variants.all?(&:valid?)
      assert_equal "link", message.variants.first.buttons.sole["kind"]
    end
  end
end
