require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/ship_images_helper"
require_relative "../support/profiles_helper"
require_relative "../support/admin_sign_in"

# The next boss spawns as soon as the old one dies, as staff and players see it: the admin queue, the dashboard stage, the live JSON, the
# landing bar and the boss pictures.
class BossSpawnTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include ShipImagesHelper
  include ProfilesHelper
  include AdminSignIn

  # The admin's world: a boss that ends Thu 26 Nov and the Friday after it (27 Nov) free.
  TODAY = Time.utc(2026, 11, 24, 12)
  NEXT_FRIDAY = Date.new(2026, 11, 27)

  setup do
    @user = users(:onboarded)
    @today = Time.current.utc.to_date
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30)
    @friday = friday_on_or_before(@today)
  end

  teardown { reset_omniauth }

  def admin!
    ENV["ADMIN_HCA_UIDS"] = users(:new_user).hca_uid
    sign_in_as users(:new_user)
  end

  def kill(boss, user: @user)
    ship = ship_damage(user, boss.hp_seconds, on: Time.current)
    Bosses::CheckDefeat.for_ship(ship)
  end

  def png_upload = upload_file(png_bytes(64, 32), name: "boss.png", type: "image/png")

  # ---- the admin queue ----

  test "the admin list shows the queue order, each boss's state and when it spawned, and no warning while somebody is queued" do
    live = make_boss(starts_on: Date.new(2026, 11, 20), name: "Live one", hp_seconds: 1 * HOUR)
    first_queued = make_boss(starts_on: NEXT_FRIDAY, name: "Queued one")
    make_boss(starts_on: NEXT_FRIDAY + 7, name: "Queued two")
    admin!
    travel_to(TODAY) { get "/admin/bosses" }

    assert_response :success
    assert_select "#boss-queue-empty", 0
    assert_select "th[scope=row]", text: /\ALive one/
    assert_select "tbody tr", text: /Live one.*Live.*Fri 20 Nov 00:00 UTC \(scheduled\)/m
    assert_select "tbody tr", text: /Queued one.*Queued.*When the live boss is defeated.*or else Fri 27 Nov 00:00 UTC.*1 next up/m
    assert_select "tbody tr", text: /Queued two.*Queued.*Fri 4 Dec 00:00 UTC.*or sooner, when the boss before it is defeated.*2/m
    assert_select "tbody tr", text: /Queued one.*Queued.*When the live boss is defeated/m do |rows|
      assert_no_match(/Scheduled/, rows.text, "no contradicting 'Scheduled <date>' above 'spawns when the live boss falls'")
    end
    assert_equal first_queued, Boss.queued(TODAY).first
  end

  test "after a spawn the list says Defeated and Live, the early spawn time, and the queue is empty so it warns" do
    first = make_boss(starts_on: Date.new(2026, 11, 20), name: "Fell early", hp_seconds: 1 * HOUR)
    second = make_boss(starts_on: NEXT_FRIDAY, name: "Took over")
    ship = ship_damage(@user, 1 * HOUR, on: TODAY - 1.hour)
    travel_to(TODAY) { Bosses::CheckDefeat.for_ship(ship) }
    admin!
    travel_to(TODAY + 1.hour) { get "/admin/bosses" }

    assert_select "tbody tr", text: /Fell early.*Defeated.*24 Nov 12:00 UTC/m
    assert_select "tbody tr", text: /Took over.*Live.*#{Regexp.escape(second.reload.spawned_at.utc.strftime('%a %-d %b %H:%M UTC'))} \(early/m
    assert_select "#boss-queue-empty", text: /No boss is queued/
    assert_select "#boss-queue-empty a[href=?]", "/admin/bosses/new"
    assert_predicate first.reload, :defeated?
  end

  test "once the live boss has fallen with nobody queued, the list and the dashboard tile say the stage is waiting, not 'when the boss falls'" do
    make_boss(starts_on: Date.new(2026, 11, 20), name: "Fallen already", hp_seconds: 1 * HOUR)
    ship = ship_damage(@user, 1 * HOUR, on: TODAY - 1.hour)
    travel_to(TODAY) { Bosses::CheckDefeat.for_ship(ship) }
    admin!

    travel_to(TODAY + 1.hour) { get "/admin/bosses" }
    assert_select "#boss-queue-empty", text: /The stage is waiting for a boss\..*Fallen already has fallen/m
    assert_select "#boss-queue-empty", text: /when the current boss falls/i, count: 0
    assert_select ".admin-boss-notice[role=status]", 1, "and the gap warning for the same week is not repeated"
    assert_select "tbody tr:first-child th a[aria-label='Edit Fallen already']", 1, "the Edit link sits with the boss's name"

    travel_to(TODAY + 1.hour) { get "/admin" }
    assert_select ".admin-link", text: /The stage is waiting for a boss/
    assert_select ".admin-dashboard__note", text: /leave out staff, simulated players and test accounts/
  end

  test "a live boss with the hits to fall but no recorded defeat shows as Defeated, and adding a boss records it and spawns the new one" do
    stuck = make_boss(starts_on: Date.new(2026, 11, 20), name: "Stuck", hp_seconds: 1 * HOUR)
    ship_damage(@user, 5 * HOUR, on: TODAY - 1.hour) # nothing ran CheckDefeat for it
    assert_nil stuck.reload.defeated_at
    admin!

    travel_to(TODAY) { get "/admin/bosses" }
    assert_select "tbody tr", text: /Stuck.*Defeated.*the hits are in/m
    assert_select "#boss-queue-empty", text: /The stage is waiting for a boss/

    travel_to(TODAY + 1.hour) { post "/admin/bosses", params: { boss: { name: "Neon", hp_hours: "50", starts_on: NEXT_FRIDAY.iso8601 } } }

    assert_equal "Added Neon. It spawned straight away because the last boss was already defeated.", flash[:notice]
    assert_predicate stuck.reload, :defeated?
    neon = Boss.find_by!(name: "Neon")
    assert_equal TODAY + 1.hour, neon.spawned_at
    assert_equal neon, Bosses::Current.at(TODAY + 2.hours)
  end

  test "with nobody queued the list warns, and so does the admin dashboard tile" do
    make_boss(starts_on: Date.new(2026, 11, 20), name: "Only one")
    admin!
    travel_to(TODAY) { get "/admin/bosses" }
    assert_select "#boss-queue-empty", text: /nobody comes next/
    get "/admin"
    assert_select ".admin-link", text: /No boss is queued/
  end

  test "adding a boss while the last one is already defeated spawns it at once and says so" do
    fallen = make_boss(starts_on: Date.new(2026, 11, 20), name: "Fallen", hp_seconds: 1 * HOUR)
    ship = ship_damage(@user, 1 * HOUR, on: TODAY - 1.hour)
    travel_to(TODAY) { Bosses::CheckDefeat.for_ship(ship) }
    assert_nil fallen.reload.closed_at, "nobody was queued"
    admin!

    travel_to(TODAY + 1.hour) { post "/admin/bosses", params: { boss: { name: "Fresh", hp_hours: "50", starts_on: NEXT_FRIDAY.iso8601 } } }

    assert_redirected_to "/admin/bosses"
    assert_equal "Added Fresh. It spawned straight away because the last boss was already defeated.", flash[:notice]
    fresh = Boss.find_by!(name: "Fresh")
    assert_equal TODAY + 1.hour, fresh.spawned_at
    assert_equal fresh.spawned_at, fallen.reload.closed_at
    assert_equal fresh, Bosses::Current.at(TODAY + 2.hours)
  end

  test "the list tells an early boss's real dates and whether it spawned because the boss before it fell or because staff added it" do
    first = fell = nil
    travel_to(TODAY - 1.day) do # both bosses exist before anything falls
      first = make_boss(starts_on: Date.new(2026, 11, 20), name: "Fell first", hp_seconds: 1 * HOUR)
      fell = make_boss(starts_on: NEXT_FRIDAY, name: "Was queued", hp_seconds: 1 * HOUR)
    end
    ship = ship_damage(@user, 1 * HOUR, on: TODAY - 1.hour)
    travel_to(TODAY) { Bosses::CheckDefeat.for_ship(ship) }
    assert_equal fell.reload.spawned_at, first.reload.closed_at
    ship_damage(@user, 1 * HOUR, on: TODAY + 30.minutes)
    travel_to(TODAY + 1.hour) { Bosses::CheckDefeat.for_ship(Ship.order(:id).last) } # the second one falls too, with nobody queued
    admin!
    travel_to(TODAY + 2.hours) { post "/admin/bosses", params: { boss: { name: "Added after", hp_hours: "50", starts_on: (NEXT_FRIDAY + 14).iso8601 } } }
    added = Boss.find_by!(name: "Added after")
    assert_not_nil added.spawned_at

    travel_to(TODAY + 3.hours) { get "/admin/bosses" }

    assert_select "tbody tr", text: /Was queued.*Defeated.*early: the boss before it fell.*Spawned Tue 24 Nov, ends Thu 3 Dec 2026.*its scheduled week is Fri 27 Nov to Thu 3 Dec/m
    assert_select "tbody tr", text: /Added after.*Live.*early: added by staff after the boss before it fell.*Spawned Tue 24 Nov, ends Thu 17 Dec 2026.*its scheduled week is Fri 11 Dec to Thu 17 Dec/m
  end

  test "the edit page of an early boss says it spawned early, when, and when it ends" do
    make_boss(starts_on: Date.new(2026, 11, 20), name: "Fell", hp_seconds: 1 * HOUR)
    queued = make_boss(starts_on: NEXT_FRIDAY, name: "Queued")
    ship = ship_damage(@user, 1 * HOUR, on: TODAY - 1.hour)
    travel_to(TODAY) { Bosses::CheckDefeat.for_ship(ship) }
    admin!

    get "/admin/bosses/#{queued.id}/edit"

    assert_select ".admin-dashboard__note", text: /Spawned early, on Tuesday 24 November at 12:00 UTC, and ends Thursday 3 December 2026\. Its scheduled week was Friday 27 November to Thursday 3 December\./
  end

  test "an early boss's stage and card name the date it ends, never a bare Thursday, and do not say 'this week'" do
    make_boss(starts_on: Date.new(2026, 11, 20), name: "Fell", hp_seconds: 1 * HOUR)
    make_boss(starts_on: NEXT_FRIDAY, name: "Early one")
    ship = ship_damage(@user, 1 * HOUR, on: TODAY - 1.hour)
    travel_to(TODAY) { Bosses::CheckDefeat.for_ship(ship) }

    presenter = Bosses::Presenter.new(user: @user, now: TODAY + 1.hour)

    assert_equal "Boss at full health, no hits yet, about 50 hours to go. Ends Thursday 3 December.", presenter.summary.sub(/about \d+ hours/, "about 50 hours")
    assert_equal "10 days left", presenter.days_left_text
    assert_not_includes presenter.contributed_text.to_s, "this week"
  end

  test "adding a boss while one is live does not spawn it" do
    make_boss(starts_on: Date.new(2026, 11, 20), name: "Standing")
    admin!
    travel_to(TODAY) { post "/admin/bosses", params: { boss: { name: "Later", hp_hours: "50", starts_on: NEXT_FRIDAY.iso8601 } } }
    assert_equal "Added Later.", flash[:notice]
    assert_nil Boss.find_by!(name: "Later").spawned_at
  end

  test "the edit form of a boss that spawned early has its health locked, and a form opened before the spawn is refused as stale" do
    make_boss(starts_on: Date.new(2026, 11, 20), name: "Fell", hp_seconds: 1 * HOUR)
    queued = make_boss(starts_on: NEXT_FRIDAY, name: "Queued")
    admin!
    travel_to(TODAY) { get "/admin/bosses/#{queued.id}/edit" }
    assert_select "input[name='boss[hp_hours]']:not([disabled])"
    assert_select ".admin-form__hint", text: /Editable until the boss spawns/
    stale_version = css_select("input[name='boss[lock_version]']").first["value"]

    ship = ship_damage(@user, 1 * HOUR, on: TODAY)
    travel_to(TODAY + 1.minute) { Bosses::CheckDefeat.for_ship(ship) }
    assert_predicate queued.reload, :spawned_early?

    travel_to(TODAY + 1.hour) do
      patch "/admin/bosses/#{queued.id}", params: { boss: { name: "Edited", hp_hours: "500", lock_version: stale_version } }
      assert_redirected_to "/admin/bosses/#{queued.id}/edit"
      assert_match(/Someone else changed Queued/, flash[:alert])
      get "/admin/bosses/#{queued.id}/edit"
    end
    assert_equal "Queued", queued.reload.name
    assert_select "input[name='boss[hp_hours]'][disabled]"
    assert_select ".admin-form__hint", text: /Locked/
  end

  test "a boss whose week was jumped over is not offered in the new-boss form" do
    # An early boss spawned two Fridays ahead of its week occupies the Fridays in between.
    make_boss(starts_on: Date.new(2026, 11, 20), name: "Fell")
    jumper = make_boss(starts_on: NEXT_FRIDAY + 14, name: "Jumper")
    Boss.find_by!(name: "Fell").update_columns(defeated_at: TODAY, closed_at: TODAY + 1.minute)
    jumper.update_columns(spawned_at: TODAY + 1.minute)
    admin!
    travel_to(TODAY + 1.hour) { get "/admin/bosses/new" }
    offered = css_select("select[name='boss[starts_on]'] option").map { |option| option["value"] }
    assert_not_includes offered, NEXT_FRIDAY.iso8601
    assert_not_includes offered, (NEXT_FRIDAY + 7).iso8601
    assert_includes offered, (NEXT_FRIDAY + 21).iso8601
  end

  # ---- the player's stage ----

  test "the dashboard shows the next boss at full health after the first one is defeated, with its own picture" do
    first = make_boss(starts_on: @friday, name: "First fell", hp_seconds: 3 * HOUR)
    second = make_boss(starts_on: @friday + 7, name: "Second rose", hp_seconds: 40 * HOUR)
    second.attach_art(ShipImages::Processor.call(png_upload, config: Bosses::ArtConfig.current))
    second.update!(art_alt: "A red thing")
    kill(first)
    assert_not_nil second.reload.spawned_at

    sign_in_as @user
    get dashboard_path
    assert_response :success
    assert_select ".stage.stage--in-progress[data-boss-id='#{second.id}']"
    assert_select ".stage__plate--name .stage__plate-text", text: "Second rose"
    assert_select "progress#stage-boss-health[value='100']"
    assert_select "img.stage__art[src^='/bosses/#{second.id}/art']"
    assert_select "img.stage__art[alt=?]", "A red thing"
    assert_select ".stage__next-boss", text: ""
    assert_select "[data-boss-live-own-key-value=?]", Bosses::Fighters.key_for(@user.id, second)
  end

  test "a boss that took over after the one before it fell says so on the stage for the next day, with the day it ends" do
    first = make_boss(starts_on: @friday, name: "First fell", hp_seconds: 3 * HOUR)
    second = make_boss(starts_on: @friday + 7, name: "Second rose", hp_seconds: 40 * HOUR)
    kill(first)
    sign_in_as @user
    get dashboard_path
    assert_select "p.stage__announce[role=status]", text: "First fell was defeated. Second rose has appeared. Ends Thursday #{second.ends_on.strftime('%-d %B')}."
    assert_select "p.stage__announce.visually-hidden", 0, "it is on the screen, not only for screen readers"

    travel_to(Time.current + 25.hours) do
      get dashboard_path
      assert_select "p.stage__announce", text: ""
    end
  end

  test "a defeated boss never invites a first hit" do
    first = make_boss(starts_on: @friday, name: "Last one", hp_seconds: 3 * HOUR)
    kill(first, user: users(:new_user))
    sign_in_as @user
    get dashboard_path
    assert_select ".stage--defeated"
    assert_no_match(/land your first hit/, response.body)
  end

  test "with nobody queued the stage keeps the fallen boss and says the next boss is on its way" do
    first = make_boss(starts_on: @friday, name: "Last one", hp_seconds: 3 * HOUR)
    kill(first)
    sign_in_as @user
    get dashboard_path
    assert_select ".stage.stage--defeated[data-boss-id='#{first.id}']"
    assert_select ".stage__next-boss", text: "The next boss is on its way."
    assert_select "progress#stage-boss-health[value='0']"
  end

  test "the poll endpoint serves the new boss with the viewer's own key, and the waiting boss with the sentence" do
    first = make_boss(starts_on: @friday, name: "Alpha", hp_seconds: 3 * HOUR)
    sign_in_as @user
    kill(first)
    get boss_fighters_path
    waiting = response.parsed_body
    assert_equal [ first.id, "defeated", "The next boss is on its way." ], waiting.values_at("boss_id", "state", "next_boss_text")

    second = make_boss(starts_on: @friday + 7, name: "Bravo", hp_seconds: 40 * HOUR)
    assert_equal second, Bosses::Spawn.fill_vacancy
    get boss_fighters_path
    json = response.parsed_body
    assert_equal [ second.id, "Bravo", 100, "in_progress", nil ], json.values_at("boss_id", "boss_name", "health_percent", "state", "next_boss_text")
    assert_equal Bosses::Fighters.key_for(@user.id, second), json["own_key"]
    assert_equal "Ship a project to land your first hit.", json["damage_text"], "the 'you dealt' sentence belongs to the new boss"
    assert_match %r{\A/assets/}, json["art"]["url"]
  end

  test "the landing page shows the new boss's health once it spawns" do
    first = make_boss(starts_on: @friday, name: "Alpha", hp_seconds: 3 * HOUR)
    make_boss(starts_on: @friday + 7, name: "Bravo", hp_seconds: 40 * HOUR)
    kill(first)
    get "/"
    assert_select ".fight__label", text: "40 of 40 hours left"
  end

  test "the landing page says defeated while nobody has taken over" do
    kill(make_boss(starts_on: @friday, hp_seconds: 3 * HOUR))
    get "/"
    assert_select ".fight__label", text: "Defeated!"
  end

  test "a boss that spawned early has a public picture at once, a queued one only for staff" do
    first = make_boss(starts_on: @friday, hp_seconds: 3 * HOUR)
    second = make_boss(starts_on: @friday + 7, hp_seconds: 40 * HOUR)
    second.attach_art(ShipImages::Processor.call(png_upload, config: Bosses::ArtConfig.current))
    second.update!(art_alt: "A red thing")
    get second.art_path
    assert_response :not_found, "queued: not shown before its week"
    kill(first)
    get second.reload.art_path
    assert_response :success
  end

  test "ships hit the boss that is live, so a ship after the spawn does not touch the fallen boss and the profile reads the new window" do
    first = make_boss(starts_on: @friday, hp_seconds: 3 * HOUR)
    second = make_boss(starts_on: @friday + 7, hp_seconds: 40 * HOUR)
    kill(first)
    travel_to(Time.current + 1.minute) { ship_damage(@user, 2 * HOUR, on: Time.current) }
    assert_equal [ 3 * HOUR, 2 * HOUR ], [ Bosses::Damage.for(first.reload), Bosses::Damage.for(second.reload) ]
    assert_equal 2 * HOUR, Bosses::Damage.for_user(second, @user)
  end
end
