require "test_helper"

# The next-step slot's cascade (Dashboard::Stage), against a plain stand-in for the presenter. Each rule has its own test; the first match wins.
class Dashboard::StageTest < ActiveSupport::TestCase
  Today = Struct.new(:seconds, :goal_minutes, :quick_met, :goal_met, keyword_init: true)
  Project = Struct.new(:name, :can_ship, :readiness, :ship, :window_seconds, :window_text, keyword_init: true)
  Fake = Struct.new(:today, :project, :commit_progress, :link, :manual, keyword_init: true) do
    def hackatime_project_to_link? = link

    def manual_commit? = manual == true
  end

  HOUR = 3600

  # `today` is today's coding in minutes, `window` the project's coding since its last ship in minutes, `uncommitted` the uncommitted time in minutes
  # (settled the way the presenter does: 10 minutes or less is none).
  def stage(today: 0, goal: 60, window: 90, uncommitted: 0, readiness: nil, ship: nil, linked: true, link: false, enabled: true, manual: false)
    can_ship = readiness.nil? ? window.positive? : readiness == :ready
    readiness ||= can_ship ? :ready : :no_hours
    readiness = :no_link unless linked
    todays = Today.new(seconds: today * 60, goal_minutes: goal, quick_met: true, goal_met: today >= goal)
    project = Project.new(name: "Pocket Pets", can_ship: can_ship && linked, readiness: readiness, ship: ship, window_seconds: window * 60, window_text: "#{window} minutes")
    progress = Dashboard::CommitProgress.new(enabled: enabled, uncommitted_seconds: Dashboard::CommitProgress.settle(uncommitted * 60))
    Dashboard::Stage.for(Fake.new(today: todays, project: project, commit_progress: progress, link: link, manual: manual))
  end

  test "the commit headline does not say GitHub for a player who does not use it" do
    assert_equal "Time to commit your work to GitHub.", stage(uncommitted: 90).headline
    assert_equal "Time to commit your work.", stage(uncommitted: 90, manual: true).headline
  end

  def draft = Struct.new(:status, :reason).new("draft", nil)
  def sent = Struct.new(:status, :reason).new("submitted", nil)

  # --- rule 0: a ship is open ---

  test "rule 0: a ship in review reads View your ship, ahead of everything else" do
    view = stage(readiness: :ship_open, ship: sent, window: 400, uncommitted: 120, today: 600)
    assert_equal :view, view.cta
    assert_equal "View your ship", view.cta_label
  end

  test "rule 0: a draft reads Continue your draft" do
    view = stage(readiness: :ship_open, ship: draft, window: 400, uncommitted: 120, today: 600)
    assert_equal :continue, view.cta
    assert_equal "Continue your draft", view.cta_label
  end

  # --- a ship sent back comes right after nothing-linked, ahead of every ship and commit step ---

  def sent_back = Struct.new(:status, :reason).new("changes_needed", "Add a README.")
  def rejected = Struct.new(:status, :reason).new("rejected", "No.")

  test "a ship sent back for changes is the step, ahead of Commit and ship, Ship, Commit and the rest" do
    [ { window: 400, uncommitted: 120, today: 600 }, { window: 90, uncommitted: 0, today: 60 }, { window: 30, uncommitted: 30, today: 0 }, { window: 0, today: 0 } ].each do |figures|
      view = stage(readiness: :ready, ship: sent_back, **figures)
      assert_equal :fix, view.cta, figures.inspect
      assert_equal "Your ship needs changes", view.cta_label
      assert_equal "Your ship needs changes.", view.headline
      assert_nil view.reason
    end
  end

  test "a rejected ship is the step too, and the project can't be shipped again" do
    view = stage(readiness: :rejected, ship: rejected, today: 60, goal: 60, window: 90, uncommitted: 120)
    assert_equal :rejected, view.cta
    assert_equal "Start your next project", view.cta_label
    assert_equal "This project was rejected.", view.headline
  end

  test "nothing linked still comes before a sent-back ship, and a newer open ship before neither (it replaces the sent-back one as the latest)" do
    assert_equal :guide, stage(linked: false, ship: sent_back).cta
    assert_equal :link, stage(linked: false, link: true, ship: sent_back).cta
    assert_equal :continue, stage(readiness: :ship_open, ship: draft).cta
  end

  # --- rule 1: nothing linked ---

  test "rule 1: no Hackatime project linked is the guide, or the link step once Hackatime has seen a project" do
    assert_equal :guide, stage(linked: false, uncommitted: 120, today: 600).cta
    assert_equal "Follow a guide", stage(linked: false).cta_label
    view = stage(linked: false, link: true)
    assert_equal :link, view.cta
    assert_equal "Link your Hackatime project", view.cta_label
  end

  # --- rule 2: over 4.5 hours since the last ship ---

  test "rule 2: over 4.5 hours since the last ship with uncommitted time is Commit and ship" do
    view = stage(window: 4 * 60 + 31, uncommitted: 30, today: 10, goal: 120)
    assert_equal :commit, view.cta
    assert_equal "Commit and ship Pocket Pets", view.cta_label
  end

  test "rule 2: exactly 4.5 hours is not over it, and the goal rules decide instead" do
    assert_equal :wait, stage(window: 270, uncommitted: 30, today: 10, goal: 120).cta
    assert_equal "Commit and ship Pocket Pets", stage(window: 271, uncommitted: 30, today: 10, goal: 120).cta_label
  end

  test "rule 2: over 4.5 hours with nothing uncommitted falls through to Ship, even short of the goal" do
    view = stage(window: 300, uncommitted: 0, today: 10, goal: 120)
    assert_equal :ship, view.cta
    assert_equal "Ship 300 minutes on Pocket Pets", view.cta_label
  end

  # --- rule 3: goal met ---

  test "rule 3: goal met with uncommitted time is Commit and ship" do
    view = stage(today: 60, goal: 60, uncommitted: 11)
    assert_equal :commit, view.cta
    assert_equal "Commit and ship Pocket Pets", view.cta_label
  end

  test "rule 3: the same button becomes Ship once the commit is found (or skipped)" do
    assert_equal "Commit and ship Pocket Pets", stage(today: 60, goal: 60, uncommitted: 45).cta_label
    view = stage(today: 60, goal: 60, uncommitted: 0)
    assert_equal :ship, view.cta
    assert_equal "Ship 90 minutes on Pocket Pets", view.cta_label
  end

  # --- rule 4: over an hour uncommitted ---

  test "rule 4: over an hour of uncommitted time, short of the goal, is Commit" do
    view = stage(today: 61, goal: 240, window: 90, uncommitted: 61)
    assert_equal :commit, view.cta
    assert_equal "Commit", view.cta_label
  end

  test "rule 4: exactly an hour uncommitted is not over it" do
    assert_equal :wait, stage(today: 60, goal: 240, uncommitted: 60).cta
  end

  # --- rule 5: keep working ---

  test "rule 5: goal not met, under 4.5 hours and little uncommitted keeps working: no Ship, no button, the goal bar" do
    view = stage(today: 30, goal: 120, window: 90, uncommitted: 30)
    assert_equal :wait, view.cta
    assert_equal "About 90 minutes until you reach today's goal. Then you can ship Pocket Pets.", view.headline
    assert_equal [ :goal ], view.ticks.map(&:key)
    assert_not view.ticks.first.done
  end

  test "the dashboard never prompts a Ship below 4.5 hours with the goal unmet, however long the window" do
    [ 1, 10, 60, 270 ].each do |window|
      assert_not_equal :ship, stage(today: 30, goal: 120, window: window, uncommitted: 0).cta, "window #{window}"
    end
  end

  test "goal met, nothing uncommitted and nothing left to ship is Done for the day: a calm line, no button" do
    view = stage(today: 120, goal: 120, window: 0, uncommitted: 0)
    assert_equal :done, view.cta
    assert_equal "Done for the day.", view.headline
  end

  test "Done for the day gives way to Commit and ship once new coding passes 10 minutes uncommitted" do
    assert_equal :done, stage(today: 120, goal: 120, window: 0, uncommitted: 10).cta
    assert_equal "Commit and ship Pocket Pets", stage(today: 130, goal: 120, window: 11, uncommitted: 11).cta_label
  end

  test "a window of 10 minutes is enough to be prompted to ship once the goal is met" do
    assert_equal :ship, stage(today: 120, goal: 120, window: 10, uncommitted: 0).cta
  end

  # --- the 10 minute threshold ---

  test "uncommitted time of 10 minutes or less counts as none, over it counts" do
    assert_equal 0, Dashboard::CommitProgress.settle(10 * 60)
    assert_equal 601, Dashboard::CommitProgress.settle(601)
    assert_equal :ship, stage(today: 60, goal: 60, uncommitted: 10).cta
    assert_equal :commit, stage(today: 60, goal: 60, uncommitted: 11).cta
  end

  # --- GitHub app not set up ---

  test "with commit checking off nothing is uncommitted, so the goal alone decides" do
    assert_equal :wait, stage(today: 60, goal: 120, uncommitted: 0, enabled: false).cta
    assert_equal :ship, stage(today: 120, goal: 120, enabled: false).cta
  end

  test "the goal bar's one tick sits at the end, with the streak mark before it" do
    view = stage(today: 10, goal: 120)
    assert_equal 100.0, view.ticks.first.percent
    assert_equal 12.5, view.streak_tick.percent
  end

  # --- v2 (flag `dashboard_v2`): NextStep's v2 cascade, no commit step, no ticks, a headline that counts to the ship mark ---

  V2Bar = Struct.new(:connect_step)
  V2Fake = Struct.new(:today, :project, :bar, :hackatime, keyword_init: true) do
    def hackatime_project_to_link? = false

    def hackatime_connect_step = hackatime

    def manual_commit? = false

    def ship_bar = bar

    def commit_progress = raise("v2 never asks for the uncommitted time")
  end

  def v2_stage(window: 90, today: 60, goal: 60, readiness: nil, ship: nil, connect: nil, hackatime: nil)
    readiness ||= window.positive? ? :ready : :no_hours
    todays = Today.new(seconds: today * 60, goal_minutes: goal, quick_met: true, goal_met: today >= goal)
    project = Project.new(name: "Pocket Pets", can_ship: window.positive?, readiness: readiness, ship: ship, window_seconds: window * 60, window_text: "#{window} minutes")
    Dashboard::Stage.for(V2Fake.new(today: todays, project: project, bar: V2Bar.new(connect), hackatime: hackatime), v2: true)
  end

  test "v2: no button and a count to the ship mark until the window reaches it, even with the goal met" do
    view = v2_stage(window: 90, today: 600, goal: 60)
    assert_equal :wait, view.cta
    assert_equal "About 3 hours of coding until you can ship Pocket Pets.", view.headline
    assert_empty view.ticks
    assert_nil view.streak_tick
  end

  test "v2: the ship step comes at the mark, with the usual label" do
    view = v2_stage(window: 270, today: 0, goal: 60)
    assert_equal :ship, view.cta
    assert_equal "Ship 270 minutes on Pocket Pets", view.cta_label
    assert_equal "You have enough coding time to ship Pocket Pets.", view.headline
    assert_equal :wait, v2_stage(window: 269).cta
  end

  test "v2: the non-ship steps are the same, and there is no commit and no done" do
    assert_equal :fix, v2_stage(readiness: :ready, ship: sent_back, window: 400).cta
    assert_equal :rejected, v2_stage(ship: rejected, window: 400).cta
    assert_equal :view, v2_stage(readiness: :ship_open, ship: sent, window: 400).cta
    assert_equal :continue, v2_stage(readiness: :ship_open, ship: draft, window: 400).cta
  end

  test "v2: with nothing else due and no commits to see, the step is to connect GitHub or pick the repository" do
    view = v2_stage(connect: :connect_github)
    assert_equal [ :connect_github, "Connect GitHub" ], [ view.cta, view.cta_label ]
    assert_equal "Connect GitHub so your commits show on the bar.", view.headline
    pick = v2_stage(connect: :pick_repo)
    assert_equal [ :connect_github, "Pick your repository" ], [ pick.cta, pick.cta_label ]
    assert_equal :ship, v2_stage(window: 280, connect: :connect_github).cta, "the ship step wins"
    assert_equal :fix, v2_stage(ship: sent_back, readiness: :ready, connect: :connect_github).cta
    assert_equal :wait, v2_stage(connect: :connect_github, hackatime: :connect).cta, "no bar is drawn while Hackatime is not syncing, so the commits have nothing to show on"
  end

  test "the default stage never reads the v2 things: the same stand-in without a bar works" do
    assert_equal :wait, stage(today: 10, goal: 120).cta
  end
end
