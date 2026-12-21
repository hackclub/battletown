require "test_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/bosses_helper"

class Ships::SubmitTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include BossesHelper

  D = ->(day) { Date.new(2026, 11, day) }

  setup do
    @user = users(:onboarded)
    @project = make_project(@user)
  end

  def events(name)
    captured = []
    subscriber = ActiveSupport::Notifications.subscribe(name) { |*args| captured << args.last }
    yield
    captured
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  test "submitting snapshots the window and emits the event with the ship id only" do
    code(@user, D[8], 2 * HOUR)
    code(@user, D[9], HOUR)
    ship = nil
    payloads = events("ship_submitted.battletown") { ship = submit_ship(@project) }

    assert ship.persisted?
    assert_equal "submitted", ship.status
    assert_equal 3 * HOUR, ship.coded_seconds
    assert_equal [ D[8], D[9] ], [ ship.window_start_date, ship.window_end_date ]
    assert_equal({ "2026-11-08" => 2 * HOUR, "2026-11-09" => HOUR }, ship.daily_seconds)
    assert_not_nil ship.submitted_at
    assert_equal [ { ship_id: ship.id } ], payloads
  end

  test "hours coded after submitting belong to the next ship" do
    code(@user, D[8], HOUR)
    first = submit_ship(@project)
    code(@user, D[9], 2 * HOUR)
    first.update_columns(status: "approved", approved_seconds: HOUR, reviewed_at: Time.current)

    second = submit_ship(@project)
    assert_equal 2 * HOUR, second.coded_seconds
    assert_equal D[9], second.window_start_date
    assert_equal HOUR, first.reload.coded_seconds, "the first snapshot never moves"
  end

  test "a project with no linked Hackatime project cannot be shipped" do
    loose = make_project(@user, name: "Loose", hackatime: nil)
    assert_raises(Ships::Submit::NoHackatimeLink) { submit_ship(loose) }
    assert_equal 0, Ship.count
  end

  test "a linked project with no hours cannot be shipped" do
    assert_raises(Ships::Submit::NoHours) { submit_ship(@project) }
  end

  test "there is no minimum: a ten minute window can be submitted" do
    code(@user, D[9], 600)
    ship = submit_ship(@project)
    assert ship.persisted?
    assert_equal "submitted", ship.status
  end

  test "no coded time cannot be submitted but can be saved as a draft details-only" do
    assert_raises(Ships::Submit::NoHours) { submit_ship(@project) }
  end

  test "the form must be valid: a missing description or repo saves nothing" do
    code(@user, D[9], HOUR)
    ship = Ships::Submit.call(project: @project, attributes: { description: "", repo_url: "" }, submit: true)
    assert_not ship.persisted?
    assert ship.errors[:description].any?
    assert ship.errors[:repo_url].any?
    assert_equal 0, Ship.count
  end

  test "waiting ships never stop the next one: a third takes only the hours after the second" do
    code(@user, D[9], HOUR)
    first = submit_ship(@project)
    assert_raises(Ships::Submit::NoHours) { submit_ship(@project) } # nothing new to ship yet
    code(@user, D[10], HOUR)
    second = submit_ship(@project)
    assert second.persisted?, second.errors.full_messages.to_sentence
    assert_operator second.window_start_date, :>, first.window_end_date, "the second window holds only hours the first does not"
    code(@user, D[11], HOUR)
    third = submit_ship(@project)
    assert third.persisted?, third.errors.full_messages.to_sentence
    assert_operator third.window_start_date, :>, second.window_end_date, "the third window holds only hours the second does not"
    assert_equal HOUR, third.coded_seconds
    assert_equal 3, Ship.where(project: @project).count(&:status_submitted?)
    assert_empty first.window_dates & third.window_dates
    assert_empty second.window_dates & third.window_dates
  end

  test "withdrawing the middle of three waiting ships gives its hours back, and nothing sits on two ships" do
    code(@user, D[9], HOUR)
    first = submit_ship(@project)
    code(@user, D[10], HOUR)
    second = submit_ship(@project)
    code(@user, D[11], HOUR)
    third = submit_ship(@project)
    assert Ships::Withdraw.call(ship: second)
    window = Ships::Window.call(@project)
    assert_equal HOUR, window.seconds, "only the withdrawn ship's day is free again"
    assert_equal [ D[10] ], window.seconds_by_date.keys
    code(@user, D[12], HOUR)
    fourth = submit_ship(@project)
    taken = [ first, third, fourth ].map(&:window_dates)
    assert_equal taken.flatten.size, taken.flatten.uniq.size, "no day is on two ships"
    assert_includes fourth.window_dates, D[10]
  end

  test "withdrawing reopens the window" do
    code(@user, D[9], HOUR)
    ship = submit_ship(@project)
    assert Ships::Window.call(@project).empty?
    assert Ships::Withdraw.call(ship: ship)
    assert_equal "withdrawn", ship.reload.status
    assert_equal HOUR, Ships::Window.call(@project).seconds
    assert_equal HOUR, submit_ship(@project).coded_seconds
  end

  test "withdrawing a decided ship does nothing" do
    code(@user, D[9], HOUR)
    ship = submit_ship(@project)
    ship.update_columns(status: "approved", approved_seconds: HOUR, reviewed_at: Time.current)
    assert_not Ships::Withdraw.call(ship: ship)
    assert_equal "approved", ship.reload.status
  end

  test "a ship that needs changes can be fixed and resubmitted as a new ship for the same window" do
    code(@user, D[9], HOUR)
    first = submit_ship(@project)
    Ships::RequestChanges.call(ship: first, reviewer: users(:new_user), todos: [ "The demo link does not open" ])
    assert_equal "changes_needed", first.reload.status

    second = submit_ship(@project, description: "Fixed the demo")
    assert second.persisted?
    assert_not_equal first.id, second.id
    assert_equal first.coded_seconds, second.coded_seconds
    assert_equal [ first.window_start_date, first.window_end_date ], [ second.window_start_date, second.window_end_date ]
  end

  test "a draft is re-snapshotted when it is submitted" do
    code(@user, D[9], HOUR)
    draft = submit_ship(@project, submit: false)
    code(@user, D[10], HOUR)
    submitted = Ships::Submit.call(project: @project, ship: draft, attributes: ship_attrs, submit: true)
    assert_equal draft.id, submitted.id
    assert_equal 2 * HOUR, submitted.coded_seconds
    assert_equal "submitted", submitted.status
  end

  test "only a draft can be changed" do
    code(@user, D[9], HOUR)
    ship = submit_ship(@project)
    assert_raises(Ships::Submit::NotEditable) { Ships::Submit.call(project: @project, ship: ship, attributes: ship_attrs, submit: true) }
  end

  test "linked time is read at submission, so unlinking afterwards does not change the snapshot" do
    code(@user, D[9], HOUR)
    ship = submit_ship(@project)
    @project.hackatime_links.destroy_all
    assert_equal HOUR, ship.reload.coded_seconds
  end

  # --- the project's details ride along (Projects::SaveDetails inside the same transaction) ---

  def submit_with_details(project_attributes, submit: true, ship: nil, **extra)
    Ships::Submit.call(project: @project, ship: ship, attributes: { description: "Built it", demo_url: "https://example.com/play", tutorial_based: false }, submit: submit, project_attributes: project_attributes, **extra)
  end

  test "the project's details are saved with the ship and the ship's links are stamped from the project" do
    code(@user, D[9], HOUR)
    ship = submit_with_details({ name: "Moon Farm", repo_url: REPO, demo_url: "https://moon.example" })
    assert ship.persisted?
    assert_equal [ "Moon Farm", REPO, "https://moon.example" ], @project.reload.values_at(:name, :repo_url, :demo_url)
    assert_equal [ REPO, "https://moon.example" ], ship.values_at(:repo_url, :demo_url)
  end

  test "a link added in the same call counts toward the ship's window" do
    @project.hackatime_links.destroy_all
    code(@user, D[9], HOUR, hackatime: "new-name")
    ship = submit_with_details({ repo_url: REPO }, hackatime_names: [ "new-name" ])
    assert_equal [ HOUR, [ "new-name" ] ], [ ship.coded_seconds, ship.hackatime_projects ]
  end

  test "bad details write nothing, not the ship and not the links" do
    code(@user, D[9], HOUR)
    ship = nil
    assert_no_difference -> { Ship.count } do
      ship = submit_with_details({ name: "x" * 61, repo_url: "https://gitlab.com/a" }, hackatime_names: [])
    end
    assert_not ship.persisted?
    assert @project.errors[:name].any? && @project.errors[:repo_url].any?
    assert_equal "Built it", ship.description
    assert_equal [ "Space Farm", [ "space-farm" ] ], [ @project.reload.name, @project.hackatime_project_names ]
  end

  test "bad details still show the ship form's own problems alongside" do
    code(@user, D[9], HOUR)
    ship = Ships::Submit.call(project: @project, attributes: { description: "" }, submit: true, project_attributes: { name: "x" * 61 })
    assert_not ship.persisted?
    assert ship.errors[:description].any?
    assert @project.errors[:name].any?
  end

  test "good details are kept when the ship is refused, and the refusal is still raised" do
    assert_raises(Ships::Submit::NoHours) { submit_with_details({ name: "Kept", repo_url: REPO }) }
    assert_equal [ "Kept", REPO ], @project.reload.values_at(:name, :repo_url)
    assert_equal 0, Ship.count

    HourEntry.delete_all
    assert_raises(Ships::Submit::NoHours) { submit_with_details({ name: "Kept again" }) }
    assert_equal "Kept again", @project.reload.name

    @project.hackatime_links.destroy_all
    assert_raises(Ships::Submit::NoHackatimeLink) { submit_with_details({ name: "Kept thrice" }) }
    assert_equal "Kept thrice", @project.reload.name
  end

  test "good details are kept when the ship form is not complete, and nothing of the ship is written" do
    code(@user, D[9], HOUR)
    ship = Ships::Submit.call(project: @project, attributes: { description: "" }, submit: true, project_attributes: { name: "Kept", repo_url: REPO })
    assert_not ship.persisted?
    assert ship.errors[:description].any?
    assert_equal [ "Kept", REPO ], @project.reload.values_at(:name, :repo_url)
    assert_equal 0, Ship.count
  end

  test "details are kept when a ship is already open too, and the open one is reported" do
    code(@user, D[9], HOUR)
    open = submit_ship(@project, submit: false)
    error = assert_raises(Ships::Submit::AlreadyOpen) { submit_with_details({ name: "Kept" }) }
    assert_equal open, error.ship
    assert_equal "Kept", @project.reload.name
  end

  test "a draft saved through the form keeps the ship and the project in step" do
    code(@user, D[9], HOUR)
    draft = submit_with_details({ repo_url: REPO }, submit: false)
    assert_equal "draft", draft.status
    updated = submit_with_details({ repo_url: "https://github.com/octo/other", demo_url: "https://example.com/play" }, ship: draft)
    assert_equal draft.id, updated.id
    assert_equal "https://github.com/octo/other", @project.reload.repo_url
    assert_equal @project.repo_url, updated.reload.repo_url
  end

  test "without project details the ship keeps its own links, as before" do
    code(@user, D[9], HOUR)
    @project.update!(repo_url: "https://github.com/octo/project-own")
    ship = submit_ship(@project)
    assert_equal REPO, ship.repo_url
    assert_equal "https://github.com/octo/project-own", @project.reload.repo_url
  end

  # ---- the boss chain ----

  test "a submitted ship is stamped with the live boss and the multiplier it gets; a draft has neither" do
    boss = make_boss(hp: 500, hp_per_hour_milli: 10_000)
    code(@user, D[9], 2 * HOUR)
    draft = submit_ship(@project, submit: false)
    assert_nil draft.boss_id
    assert_equal 1000, draft.damage_multiplier_milli

    ship = Ships::Submit.call(project: @project, ship: draft, attributes: ship_attrs, submit: true)
    assert_equal draft.id, ship.id
    assert_equal [ boss.id, 10_000 ], [ ship.reload.boss_id, ship.damage_multiplier_milli ]
    assert_equal 2 * 10 * HOUR, Bosses::Damage.for(boss), "two hours at 10 HP an hour"
  end

  test "the multiplier is the boss's base times last week's bonus, fixed on the ship" do
    boss = make_boss(hp: 500, hp_per_hour_milli: 10_000)
    ship_damage(users(:new_user), 100 * HOUR, on: Time.utc(2026, 11, 17, 12), boss: nil) # last week: 100 h shipped, +20%
    code(@user, D[23], HOUR)
    at = Time.utc(2026, 11, 24, 12)
    ship = travel_to(at) { Ships::Submit.call(project: @project, attributes: ship_attrs, submit: true, now: at) }

    assert_equal 12_000, ship.damage_multiplier_milli
    assert_equal boss.id, ship.boss_id
    Ship.where(id: ship.id).update_all(approved_seconds: nil) # nothing a later change does moves the stamp
    assert_equal 12_000, ship.reload.damage_multiplier_milli
  end

  test "submitting on an empty chain starts it, in the same transaction, so a ship is never without a boss" do
    assert_equal 0, Boss.count
    code(@user, D[9], HOUR)
    ship = nil
    assert_difference "Boss.count", 1 do
      ship = submit_ship(@project)
    end
    assert_equal Boss.live.first.id, ship.boss_id
  end

  test "a ship the form refuses is not stamped, and its errors do not mention the boss" do
    make_boss
    code(@user, D[9], HOUR)
    ship = Ships::Submit.call(project: @project, attributes: ship_attrs(description: ""), submit: true)
    assert_not ship.persisted?
    assert_empty ship.errors[:boss]
    assert_includes ship.errors.attribute_names, :description
  end

  test "a refused project (no coded time) takes no chain lock and writes no boss" do
    make_boss
    assert_raises(Ships::Submit::NoHours) { submit_ship(@project) }
    assert_equal 0, Ship.count
  end

  test "the ship that brings the boss down is credited with the defeat and the successor, and the stage is told" do
    boss = make_boss(hp: 1, hp_per_hour_milli: 1000)
    code(@user, D[9], HOUR)
    pushed = []
    stub_method(Bosses::Live, :ship_submitted, ->(ship, defeated: false) { pushed << [ ship.id, defeated ] }) do
      @ship = submit_ship(@project)
    end

    assert_equal [ [ @ship.id, true ] ], pushed
    assert_predicate boss.reload, :defeated?
    successor = Boss.live.first
    assert_tracked :boss_defeated, boss_id: boss.id
    assert_tracked :boss_spawned, boss_id: successor.id
  end

  test "a ship that does not kill reports no defeat" do
    make_boss(hp: 500)
    code(@user, D[9], HOUR)
    pushed = []
    stub_method(Bosses::Live, :ship_submitted, ->(ship, defeated: false) { pushed << defeated }) { submit_ship(@project) }
    assert_equal [ false ], pushed
    assert_not_tracked :boss_defeated
    assert_not_tracked :boss_spawned
  end

  test "a defeat that fails to record never fails the ship: it stays submitted and attached to the boss" do
    boss = make_boss(hp: 1, hp_per_hour_milli: 1000)
    code(@user, D[9], HOUR)
    ship = stub_method(Bosses::Spawn, :after, ->(*, **) { raise "boom" }) { submit_ship(@project) }.then { Ship.find_by!(project_id: @project.id) }

    assert_equal [ "submitted", boss.id ], [ ship.status, ship.boss_id ]
    assert_nil boss.reload.defeated_at
    assert_equal 1, Boss.count
  end

  test "approving takes no chain lock; rejecting and withdrawing a submitted ship take it once, last (user, project, ship, chain), so there is no lock cycle" do
    make_boss
    ships = %w[one two three].map do |name|
      project = make_project(@user, name: "Lock #{name}", hackatime: "lock-#{name}")
      code(@user, D[9], HOUR, hackatime: "lock-#{name}")
      submit_ship(project)
    end
    locked = []
    # Each takes it once, inside the transaction that holds the ship row.
    stub_method(Bosses::Chain, :lock!, -> { locked << true }) do
      Ships::Approve.call(ship: ships[0], reviewer: users(:new_user), approved_seconds: HOUR)
      assert_empty locked, "approval never takes the chain lock"
      Ships::RequestChanges.call(ship: ships[1], reviewer: users(:new_user), todos: [ "No" ])
      assert_equal 1, locked.size
      Ships::Withdraw.call(ship: ships[2])
      assert_equal 2, locked.size
    end
  end
end
