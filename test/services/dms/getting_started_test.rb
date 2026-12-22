require "test_helper"
require_relative "../../support/ported_dms_helper"
require Rails.root.join("db/migrate/20261222100000_seed_getting_started_dm")

# Dms::GettingStarted: the branching getting-started DM. Nothing here reaches Slack or Hackatime: Slack is a FakeAdapter, the player's sync is stubbed.
class Dms::GettingStartedTest < ActiveSupport::TestCase
  include PortedDmsHelper

  GS = Dms::GettingStarted

  setup do
    seed_ported(on: %w[plugin_setup])
    DmMessage.where(key: GS::KEY).destroy_all
    ActiveRecord::Migration.suppress_messages { SeedGettingStartedDm.new.up }
    @user = player
    @connection = connect_hackatime(@user)
    travel_to NOON
    @adapter = FakeAdapter.new
    @syncs = 0
  end

  teardown { travel_back }

  def enable! = dm_row(GS::KEY).update!(enabled: true)

  def offered
    enable!
    send = pacing_offer(GS, @user)
    send.update!(status: "sent", sent_at: Time.current, slack_channel: "D1", slack_ts: "1.2")
    send
  end

  def press(send, action = "dm:getting_started:go_1", to: "ht", clicker: @user.slack_id, token: send.token)
    action = SlackInteractions::Action.new(slack_user_id: clicker, action_id: action, value: { "t" => token, "v" => to }, response_url: nil, channel: "D1", message_ts: "1.2")
    stub_method(Notifications::Slack, :adapter, -> { @adapter }) { Dms::ButtonHandler.call(action) }
  end

  def go(send, *steps) = steps.each { |step| press(send, "dm:getting_started:go_1", to: step) }

  def shown = @adapter.updates.last
  def labels(update = shown) = update[:blocks].find { |block| block[:type] == "actions" }[:elements].map { |element| element[:text][:text] }

  # Stubs the player's own sync: `crediting` is what it records (nothing, or a Hackatime entry), `error` makes it raise.
  def with_sync(crediting: false, error: nil, &block)
    stub_method(Hackatime::SyncNow, :now, lambda { |user|
      @syncs += 1
      raise error if error

      HourEntry.create!(user: user, source: "hackatime", hackatime_project: "x", seconds: 600, local_date: TODAY, idempotency_key: SecureRandom.hex(6)) if crediting
      nil
    }, &block)
  end

  # --- the script ---

  test "the seeded opening message is off, valid, once per person, and says the approved words with three buttons" do
    row = dm_row(GS::KEY)
    assert_not row.enabled?
    assert_equal [ "Getting started", 1, "comfort", "players" ], [ row.name, row.max_sends_per_user, row.lane, row.audience ]
    variant = row.variants.sole
    assert variant.valid?
    assert_equal "haii!! you signed up for battletown but it looks like you haven't started coding yet, what's up? :)", variant.body
    assert_equal [ "I need help setting up Hackatime", "I don't know what to work on", "I need help with something else" ], variant.buttons.map { |button| button["label"] }
    assert_equal GS::START_CHOICES.keys, variant.buttons.map { |button| button["value_template"] }
    assert_equal count = DmVariant.count, (ActiveRecord::Migration.suppress_messages { SeedGettingStartedDm.new.up }; DmVariant.count)
    assert_equal 1, count - DmVariant.where.not(dm_message_id: row.id).count
  end

  test "every button leads somewhere that exists, and every step can be reached from the opening message" do
    GS::STEPS.each_value { |step| step.buttons.each { |button| assert(button.to ? (GS::STEPS.key?(button.to) || [ GS::START, GS::CHECK ].include?(button.to)) : GS::LINKS.key?(button.link)) } }
    assert_equal (GS::STEPS.keys + [ GS::START, GS::CHECK ]).sort, GS.reachable.to_a.sort
  end

  test "Slack's limits: at most 25 elements in a row, button text at most 75 characters, one primary, unique ids, links are plain web addresses" do
    send = offered
    GS::STEPS.each_key do |id|
      elements = GS.content(send, id).blocks.last[:elements]
      assert_operator elements.size, :<=, 25, id
      assert_operator elements.map { |element| element[:action_id] }.uniq.size, :==, elements.size, id
      elements.each { |element| assert_operator element[:text][:text].length, :<=, 75, id }
      assert_operator elements.count { |element| element[:style] == "primary" }, :<=, 1, id
      assert_operator elements.sum { |element| element[:value].to_s.length }, :<, 2000
    end
    GS::LINKS.each_key { |name| assert_match(%r{\Ahttps?://}, GS::LINKS.fetch(name).call, name) }
  end

  test "the step texts are the approved script, and the links go where it says" do
    send = offered
    assert_equal "okay so for VS Code:\n\n1. open Extensions, search for Hackatime Time Tracker and install it (not the one just called Hackatime, that one's unofficial)\n2. restart VS Code and code for a couple of minutes\n\nthen hit the button and i'll check if it's working",
                 GS.content(send, "vs").text
    assert_equal [ "Check if it works", "Open the full guide", "Back" ], GS.content(send, "vs").blocks.last[:elements].map { |e| e[:text][:text] }
    assert_includes GS.content(send, "not_yet").text, "if it's still not working, ask in <#C0CUFJFTQ9E> and someone will help you out"
    assert_equal "https://hackclub.enterprise.slack.com/archives/C0CUFJFTQ9E", GS::LINKS.fetch(:help).call
    assert_equal OnboardingsHelper::HACKATIME_EDITORS.find { |e| e[:key] == "jetbrains" }[:url], GS::LINKS.fetch(:jetbrains_guide).call
    assert_equal OnboardingsHelper::HACKATIME_EDITOR_GUIDES_URL, GS::LINKS.fetch(:editor_guides).call
    assert_equal Jams::URL, GS::LINKS.fetch(:jams).call
    assert_equal Notifications::Links.dashboard, GS::LINKS.fetch(:dashboard).call
    link = GS.content(send, "works").blocks.last[:elements].first
    assert_equal "Pick my project", link[:text][:text]
    assert_equal GS::LINKS.fetch(:dashboard).call, Dms::Content.link_target(send, GS::LINK_BASE + GS::LINKS.keys.index(:dashboard))
    assert_nil Dms::Content.link_target(send, GS::LINK_BASE + 50)
  end

  # --- who gets it ---

  test "the audience is PluginSetup's: connected over a day ago, synced, healthy, no Hackatime time ever" do
    send = offered
    assert_equal [ "queued", "getting_started" ], [ send.status.sub("sent", "queued"), send.subject_key ]
    assert_equal "haii!! you signed up for battletown but it looks like you haven't started coding yet, what's up? :)", text_of(send)
    assert_equal %w[go_1 go_2 go_3], Dms::Content.for_send(send).blocks.last[:elements].map { |e| e[:action_id].split(":").last }

    @connection.update!(connected_at: NOON - 23.hours)
    assert_nil pacing_offer(GS, player.tap { |other| connect_hackatime(other, connected_at: NOON - 1.hour) })
    other = player
    connect_hackatime(other)
    HourEntry.create!(user: other, source: "hackatime", hackatime_project: "elsewhere", seconds: 60, local_date: TODAY - 1, idempotency_key: "k9")
    assert_nil pacing_offer(GS, other)
  end

  test "one send per person ever" do
    enable!
    first = pacing_offer(GS, @user)
    assert first
    DmSend.update_all(status: "sent", sent_at: NOON)
    assert_nil pacing_offer(GS, @user, now: NOON + 5.days)
    assert_nil pacing_offer(GS, @user, now: NOON + 40.days)
  end

  test "it and the plugin setup message never go to the same person" do
    enable!
    assert_nil pacing_offer(Dms::PluginSetup, @user) # on together: the plugin message steps aside
    DmMessage.where(key: GS::KEY).update_all(enabled: false)
    plugin = pacing_offer(Dms::PluginSetup, @user)
    assert plugin # off: plugin setup works as before
    plugin.update!(status: "sent", sent_at: NOON)
    enable!
    assert_nil pacing_offer(GS, @user, now: NOON + 4.days)

    fresh = player
    connect_hackatime(fresh)
    send = pacing_offer(GS, fresh)
    send.update!(status: "sent", sent_at: NOON)
    DmMessage.where(key: GS::KEY).update_all(enabled: false)
    assert_nil pacing_offer(Dms::PluginSetup, fresh, now: NOON + 4.days) # sent once: plugin setup never follows it
  end

  test "the decider's candidate list holds it for the audience and drops it when the plugin message is the other one" do
    enable!
    state = Dms::Pacing::State.new(@user, now: Time.current)
    keys = Dms::Pacing::Candidates.gather(state, :tick).map(&:key)
    assert_includes keys, GS::KEY
    assert_not_includes keys, "plugin_setup"
  end

  # --- presses ---

  test "a press moves the same message to the button's step, with that step's buttons" do
    send = offered
    press(send, "dm:getting_started:go_1", to: "ht")
    assert_equal "no problem! what do you code in?", shown[:text]
    assert_equal [ "VS Code", "Cursor", "JetBrains", "Something else", "Back" ], labels
    assert_equal [ "D1", "1.2" ], [ shown[:channel], shown[:ts] ]
    press(send, "dm:getting_started:go_1", to: "vs")
    assert_includes shown[:text], "okay so for VS Code"
    press(send, "dm:getting_started:go_3", to: "ht")
    press(send, "dm:getting_started:go_5", to: "start") # back to the opening message
    assert_equal text_of(send), shown[:text]
    assert_equal %w[go_1 go_2 go_3], shown[:blocks].last[:elements].map { |e| e[:action_id].split(":").last }
    assert_equal %w[ht vs ht start], send.reload.vars["gs_path"].map { |e| e["s"] }
    assert_equal "ht", send.vars["gs_first"]
  end

  test "the idea path, the other path and the end of the conversation" do
    send = offered
    go(send, "idea", "game", "game2", "game", "go")
    assert_includes shown[:text], "is your Hackatime set up?"
    go(send, "end")
    assert_includes shown[:text], "awesome, start coding"
    assert_equal [ "Open Battletown" ], labels
    assert_equal %w[idea game game2 game go end], send.reload.vars["gs_path"].map { |e| e["s"] }
    other = DmSend.find(send.id)
    other.update!(vars: other.vars.merge("gs_step" => "start"))
    go(other, "other")
    assert_includes shown[:text], "ask in <#C0CUFJFTQ9E> and tell us what's going on"
  end

  test "only the person it was sent to counts" do
    send = offered
    assert_raises(SlackInteractions::WrongClicker) { press(send, clicker: "U_SOMEONE_ELSE") } # SlackInteractionJob logs it and drops the press
    assert_empty @adapter.updates
    assert_nil send.reload.vars["gs_path"]
    assert_nil send.acted_at
  end

  test "an unknown or stale button keeps the neutral note" do
    send = offered
    press(send, to: "nowhere")
    assert_equal "That button isn't active any more.", shown[:text]
    press(send, token: "no-such-token")
    assert_equal 2, @adapter.updates.size
    press(send, "dm:project_link:confirm_1", to: "ht") # a button of another message
    assert_equal "That button isn't active any more.", shown[:text]
    assert_nil send.reload.vars["gs_path"]
  end

  test "a double press, or a late tap on an old screen, shows the step on screen again and records nothing twice" do
    send = offered
    press(send, to: "ht")
    press(send, to: "ht")
    press(send, to: "vs")
    press(send, to: "game") # not a button of the VS Code step
    assert_includes shown[:text], "okay so for VS Code"
    assert_equal %w[ht vs], send.reload.vars["gs_path"].map { |e| e["s"] }
    assert_equal "vs", send.vars["gs_step"]
  end

  test "a card a later message took over (closed) is left alone" do
    send = offered
    send.update!(retired_at: Time.current)
    press(send, to: "ht")
    assert_empty @adapter.updates
  end

  test "a muted player's conversation carries on, and nothing new is sent" do
    send = offered
    @user.update_columns(dm_muted_at: Time.current)
    press(send, to: "ht")
    assert_equal "no problem! what do you code in?", shown[:text]
    assert_empty @adapter.calls
  end

  # --- the check ---

  test "check: Hackatime time already stored is working, with no sync" do
    send = offered
    HourEntry.create!(user: @user, source: "hackatime", hackatime_project: "elsewhere", seconds: 60, local_date: TODAY, idempotency_key: "k1")
    go(send, "ht", "vs")
    with_sync { press(send, "dm:getting_started:go_1", to: "check") }
    assert_equal 0, @syncs
    assert_includes shown[:text], "it's working!! i can see your coding time :)"
    assert_equal [ "Pick my project" ], labels
    assert_equal %w[ht vs check works], send.reload.vars["gs_path"].map { |e| e["s"] }
    assert_nil send.vars["gs_checking"]
  end

  test "check: no entry stored runs the player's own sync, then looks again" do
    send = offered
    go(send, "ht", "vs")
    with_sync(crediting: true) { press(send, "dm:getting_started:go_1", to: "check") }
    assert_equal 1, @syncs
    assert_includes shown[:text], "it's working!!"
  end

  test "check: still no time after the sync is not_yet, with check again, the help channel and back" do
    send = offered
    go(send, "ht", "vs")
    with_sync { press(send, "dm:getting_started:go_1", to: "check") }
    assert_equal 1, @syncs
    assert_includes shown[:text], "i can't see any time yet"
    assert_equal [ "Check again", "Ask in #battletown-help", "Back" ], labels
    with_sync(crediting: true) { press(send, "dm:getting_started:go_1", to: "check") }
    assert_includes shown[:text], "it's working!!"
    assert_equal %w[ht vs check not_yet check works], send.reload.vars["gs_path"].map { |e| e["s"] }
  end

  test "check: a sync that fails never claims it is working" do
    send = offered
    go(send, "ht", "vs")
    with_sync(error: Net::ReadTimeout.new) { press(send, "dm:getting_started:go_1", to: "check") }
    assert_includes shown[:text], "i can't see any time yet"
    with_sync(error: Hackatime::Client::Error.new("broken")) { press(send, "dm:getting_started:go_1", to: "check") }
    assert_includes shown[:text], "i can't see any time yet"
  end

  test "check: a double press checks once, and no lock is held while it runs" do
    send = offered
    go(send, "ht", "vs")
    baseline = DmSend.connection.open_transactions # the test's own transaction
    lock_free = nil
    stub_method(Hackatime::SyncNow, :now, lambda { |user|
      @syncs += 1
      lock_free = DmSend.connection.open_transactions == baseline
      press(send, "dm:getting_started:go_1", to: "check") # a second press while the first check runs
      nil
    }) { press(send, "dm:getting_started:go_1", to: "check") }
    assert_equal 1, @syncs
    assert lock_free, "the check ran inside a transaction (the send row was locked)"
    assert_equal 1, @adapter.updates.count { |update| update[:text].include?("i can't see any time yet") }
  end

  test "check: if a later message closed the card while it looked, the card is not brought back" do
    send = offered
    go(send, "ht", "vs")
    before = @adapter.updates.size
    stub_method(Hackatime::SyncNow, :now, ->(_user) { send.update!(retired_at: Time.current) }) { press(send, "dm:getting_started:go_1", to: "check") }
    assert_equal before, @adapter.updates.size
  end

  # --- the path ---

  test "the first choice and every press are kept, and counted by first choice" do
    one = offered
    go(one, "idea", "game")
    two = begin
      @user = player.tap { |u| connect_hackatime(u) }
      offered
    end
    go(two, "ht", "vs")
    three = begin
      @user = player.tap { |u| connect_hackatime(u) }
      offered
    end
    go(three, "ht")
    four = begin
      @user = player.tap { |u| connect_hackatime(u) }
      offered
    end
    assert_equal "idea", one.reload.vars["gs_first"]
    assert_equal "ht", two.reload.vars["gs_first"]
    assert_equal "go", one.action
    assert_equal({ "ht" => 2, "idea" => 1, nil => 1 }, GS.first_choice_counts)
    assert_equal four.id, DmSend.where("vars ->> 'gs_first' IS NULL").sole.id
    assert_equal [ 2, 1 ], DmSend.where(dm_message: dm_row(GS::KEY)).group("vars ->> 'gs_first'").order(Arel.sql("count(*) DESC")).count.values.first(2)
  end

  test "a test send's buttons work for the admin who got it, and leave no mark on the counts" do
    admin = player
    admin.update_columns(slack_id: "UADMIN1")
    variant = dm_row(GS::KEY).variants.sole
    result = Dms::TestSender.call(admin: admin, variant: variant, vars: {}, adapter: @adapter)
    assert result.ok?
    test_send = DmSend.where(user: admin, test: true).sole
    press(test_send, "dm:getting_started:go_1", to: "ht", clicker: "UADMIN1")
    assert_equal "no problem! what do you code in?", shown[:text]
    assert_equal({}, GS.first_choice_counts)
  end

  # --- pacing: the live card ---

  test "a card nobody touched, whose need is met (Hackatime time arrived), becomes the plugin message's one-line result" do
    send = offered
    state = Dms::Pacing::State.new(@user, now: Time.current)
    assert Dms::Pacing::Recheck.verdict(send, state).true_now
    HourEntry.create!(user: @user, source: "hackatime", hackatime_project: "p", seconds: 60, local_date: TODAY, idempotency_key: "k2")
    verdict = Dms::Pacing::Recheck.verdict(send, Dms::Pacing::State.new(@user, now: Time.current))
    assert_not verdict.true_now
    assert_equal "Hackatime time is arriving ✓ Nice, you're set up.", verdict.note
  end

  test "a conversation the player started is never wiped because their time arrived" do
    send = offered
    go(send, "ht", "vs")
    HourEntry.create!(user: @user, source: "hackatime", hackatime_project: "p", seconds: 60, local_date: TODAY, idempotency_key: "k3")
    assert Dms::Pacing::Recheck.verdict(send.reload, Dms::Pacing::State.new(@user, now: Time.current)).true_now
    with_env("NOTIFICATIONS_ENABLED" => "true") do
      stub_method(Notifications::Slack, :adapter, -> { @adapter }) { Dms::Pacing::Living.reconcile(Dms::Pacing::State.new(@user, now: Time.current)) }
    end
    assert_nil send.reload.retired_at
    assert_equal 2, @adapter.updates.size # only the two presses
  end

  test "a later message takes the card over with one line; the buttons are gone and a late press changes nothing" do
    send = offered
    go(send, "ht", "vs")
    later = DmSend.create!(user: @user, dm_message: dm_row("plugin_setup"), dm_variant: dm_row("plugin_setup").variants.first, subject_key: "x", status: "sent", sent_at: Time.current,
                           slack_channel: "D1", slack_ts: "9.9")
    with_env("NOTIFICATIONS_ENABLED" => "true") do
      stub_method(Notifications::Slack, :adapter, -> { @adapter }) { Dms::Pacing::Living.supersede(@user, except: later, now: Time.current) }
    end
    assert send.reload.retired_at
    assert_equal "Superseded by the message below.", shown[:text]
    count = @adapter.updates.size
    press(send, "dm:getting_started:go_1", to: "check")
    assert_equal count, @adapter.updates.size
  end

  test "a queued, never-opened send is vetoed once the time has arrived" do
    send = DmSend.find(offered.id)
    send.update!(status: "queued")
    HourEntry.create!(user: @user, source: "hackatime", hackatime_project: "p", seconds: 60, local_date: TODAY, idempotency_key: "k4")
    row = Struct.new(:subject_id).new(send.id)
    assert_equal "no_longer_true", Dms::Pacing::Recheck.veto(row, @user, now: Time.current)
  end

  test "the goal is the same as the plugin message's: a first Hackatime entry within 48 hours" do
    send = offered
    HourEntry.create!(user: @user, source: "hackatime", hackatime_project: "p", seconds: 60, local_date: TODAY, idempotency_key: "k5", recorded_at: NOON + 3.hours)
    assert_equal 1, Dms::Conversions.call(@user, now: NOON + 4.hours)
    assert send.reload.converted_at
  end
end
