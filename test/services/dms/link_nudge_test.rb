require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"
require Rails.root.join("db/migrate/20261209170000_seed_project_link_dm")

class Dms::LinkNudgeTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper

  NOON = Time.utc(2026, 12, 9, 12, 0) # a Wednesday, ISO week 50

  setup do
    DmMessage.where(key: %w[intro project_link]).destroy_all
    ActiveRecord::Migration.suppress_messages { SeedProjectLinkDm.new.up }
    @message = DmMessage.find_by!(key: "project_link")
    @message.update!(enabled: true)
    @user = create_user(prize_key: "tshirt")
    connect(@user)
    travel_to NOON
  end

  teardown { travel_back }

  def connect(user, **attrs)
    HackatimeConnection.create!({ user: user, hackatime_uid: SecureRandom.random_number(10**9).to_s, access_token: "t", scopes: "profile read",
                                  connected_at: Time.current }.merge(attrs))
  end

  def hours(user, name, seconds, days_ago: 0, source: "hackatime")
    date = Date.new(2026, 12, 9) - days_ago
    HourEntry.create!(user: user, source: source, hackatime_project: name, seconds: seconds, local_date: date, idempotency_key: SecureRandom.hex(8), note: "n")
  end

  def nudge(user = @user) = pacing_offer(Dms::LinkNudge, user)

  test "the seeded message is off, quiet, and its one variant renders for a player with or without a prize" do
    seeded = nil
    DmMessage.where(key: "project_link").destroy_all
    ActiveRecord::Migration.suppress_messages { SeedProjectLinkDm.new.up }
    seeded = DmMessage.find_by!(key: "project_link")

    assert_not seeded.enabled?
    assert_equal [ 72, 3 ], [ seeded.cooldown_hours, seeded.max_sends_per_user ]
    variant = seeded.variants.sole
    assert variant.valid?
    [ User.new(prize_key: "tshirt"), User.new ].each do |person|
      values = Dms::LinkNudge.vars(person, [ { "name" => "space-farm", "seconds" => 5400 } ])
      assert variant.renderable?(values)
    end
  end

  test "a player who coded on projects lately is offered them, best first, with their hours" do
    hours(@user, "small", 1800)
    hours(@user, "big", 7200, days_ago: 1)
    hours(@user, "mid", 3600, days_ago: 2)
    hours(@user, "four", 600)

    send = nudge

    assert_equal "queued", send.status
    assert_equal %w[big mid small], send.vars["candidates"].map { |c| c["name"] }
    assert_equal [ "big", "2", "mid", "1", "small", "0.5" ], send.vars.values_at("c1_name", "c1_hours", "c2_name", "c2_hours", "c3_name", "c3_hours")
    assert_equal "*#{Prize.find('tshirt').name}*", send.vars["goal"]
    assert_match(/\Aproject_link:\h{8}:b0\z/, send.subject_key, "the subject names this set of projects and the first message of it")
  end

  test "a player with no picked prize still gets a renderable message" do
    @user.update_columns(prize_key: nil)
    hours(@user, "solo", 3600)
    send = nudge
    assert_equal "your prize", send.vars["goal"]
    assert Dms::Content.for_send(send)
  end

  test "the DM has one button per candidate, labeled with name and hours, then None of these; the value is the number, never the name" do
    hours(@user, "alpha", 5400)
    hours(@user, "beta", 1800)
    content = Dms::Content.for_send(nudge)
    elements = content.blocks.last[:elements]

    assert_equal [ "alpha · 1.5h", "beta · 0.5h", "None of these" ], elements.map { |e| e[:text][:text] }
    assert_equal %w[dm:project_link:confirm_1 dm:project_link:confirm_2 dm:project_link:none], elements.map { |e| e[:action_id] }
    values = elements.map { |e| JSON.parse(e[:value]) }
    assert_equal [ "0", "1", nil ], values.map { |v| v["v"] }
    assert_equal 1, values.map { |v| v["t"] }.uniq.size
    assert_not_includes elements.map { |e| e[:value] }.join, "alpha"
  end

  test "only the top three are offered" do
    5.times { |i| hours(@user, "p#{i}", 1000 * (i + 1)) }
    assert_equal %w[p4 p3 p2], nudge.vars["candidates"].map { |c| c["name"] }
  end

  test "a project with hours only before the last three days is not offered, though it ranks on the week's total" do
    hours(@user, "old", 36_000, days_ago: 4)
    hours(@user, "fresh", 600)
    assert_equal %w[fresh], nudge.vars["candidates"].map { |c| c["name"] }
  end

  test "time older than the week or other sources do not count" do
    hours(@user, "old", 3600, days_ago: 8)
    hours(@user, "manual", 3600, source: "manual")
    assert_nil nudge
    hours(@user, "fresh", 600)
    assert_equal %w[fresh], nudge.vars["candidates"].map { |c| c["name"] }
  end

  test "nobody with no recent hackatime hours is offered anything" do
    assert_nil nudge
    assert_equal 0, DmSend.count
  end

  test "someone with a real link is left alone, a made-up staff link does not stop it" do
    hours(@user, "alpha", 3600)
    project = @user.projects.create!(name: "Mine", kind: "undecided")
    project.hackatime_links.create!(user: @user, hackatime_project: HackatimeLink::STAFF_SIMULATION_NAME, link_method: "manual")
    assert nudge
    DmSend.delete_all
    project.hackatime_links.create!(user: @user, hackatime_project: "something", link_method: "manual")
    assert_nil nudge
  end

  test "a player who must reconnect, has no connection, or is not onboarded is left alone" do
    hours(@user, "alpha", 3600)
    @user.hackatime_connection.update!(needs_reconnect: true)
    assert_nil nudge
    @user.hackatime_connection.update!(needs_reconnect: false)
    @user.update_columns(onboarded_at: nil)
    assert_nil nudge

    other = create_user
    hours(other, "alpha", 3600)
    assert_nil nudge(other)
  end

  test "a player with two projects is left alone: there would be a choice of which" do
    hours(@user, "alpha", 3600)
    2.times { |i| @user.projects.create!(name: "P#{i}", kind: "undecided") }
    assert_nil nudge
  end

  test "names they said none of these about, or declined on their project, are not offered again" do
    hours(@user, "no", 7200)
    hours(@user, "declined", 5400)
    hours(@user, "yes", 3600)
    earlier = DmSend.create!(user: @user, dm_message: @message, subject_key: "project_link:#{@user.id}:2026-W40", status: "sent", sent_at: 30.days.ago,
                             action: "none", vars: { "candidates" => [ { "name" => "no", "seconds" => 1 } ] })
    project = @user.projects.create!(name: "Mine", kind: "undecided")
    Projects::LinkSuggestions.remember_decline!(project, "declined")

    assert_equal %w[yes], nudge.vars["candidates"].map { |c| c["name"] }
    assert_not_nil earlier
  end

  test "it goes through the engine: a disabled message offers nothing" do
    hours(@user, "alpha", 3600)
    @message.update!(enabled: false)
    assert_no_difference [ "DmSend.count", "Notification.count" ] do
      assert_nil nudge
    end
  end

  test "the engine's cooldown, send cap and once-a-week subject all apply" do
    hours(@user, "alpha", 3600)
    assert nudge
    assert_nil nudge, "the same week is one offer"

    travel_to NOON + 2.days # Friday, still the same week and inside 72 hours
    assert_nil nudge
    travel_to NOON + 6.days # next Tuesday: a new week, past the cooldown
    hours(@user, "alpha", 600, days_ago: -6)
    assert nudge
    assert_equal 2, DmSend.where(user: @user, dm_message: @message).count

    DmSend.where(user: @user, dm_message: @message).update_all(status: "sent", sent_at: 30.days.ago)
    travel_to NOON + 14.days
    hours(@user, "alpha", 600, days_ago: -14)
    assert nudge
    travel_to NOON + 21.days
    hours(@user, "alpha", 600, days_ago: -21)
    assert_nil nudge, "three offers is the most"
  end

  test "the intro gate holds it back while the intro has not been sent" do
    create_dm(key: "intro", max_sends_per_user: 1, counts_toward_caps: false, variants: [ { label: "default", body: "Hi {goal}" } ])
    hours(@user, "alpha", 3600)
    assert_nil nudge
    assert_equal [ "intro" ], DmSend.all.map { |s| s.dm_message.key }
  end
end
