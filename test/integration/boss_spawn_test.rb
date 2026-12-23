require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/profiles_helper"

# The next boss appears the moment the old one falls, as players see it: the dashboard stage, the live JSON, the landing bar and the boss
# pictures. (The admin side of the chain is in admin_bosses_test.rb.)
class BossSpawnTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include ProfilesHelper

  setup do
    @user = users(:onboarded)
    @today = Time.current.utc.to_date
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30)
    @first = make_boss(name: "First fell", hp: 3, hp_per_hour_milli: 1_000, spawned_at: Time.current - 2.days)
  end

  teardown { reset_omniauth }

  # Ships what it takes to bring `boss` down and settles it the way a submit does. Returns the boss that took over.
  def kill(boss, user: @user)
    ship = ship_damage(user, boss.hp * HOUR, on: Time.current, boss: boss)
    Bosses::Assign.settle(ship)
    Boss.live.first
  end

  # ---- the player's stage ----

  test "the dashboard shows the next boss at full health after the first one falls, with its own name and picture and no fallen boss left behind" do
    image = make_boss_image(alt: "A red thing", width: 64, height: 32)
    BossName.create!(name: "Second rose")
    second = kill(@first)
    assert_equal [ "Second rose", image.id ], [ second.name, second.boss_image_id ]

    sign_in_as @user
    get dashboard_path
    assert_response :success
    assert_select ".stage.stage--in-progress[data-boss-id='#{second.id}']"
    assert_select ".stage--defeated, .stage--escaped", 0
    assert_select ".stage__plate--name .stage__plate-text", text: "Second rose"
    assert_select "progress#stage-boss-health[value='100']"
    assert_select "img.stage__art[src=?][alt=?]", "/bosses/#{second.id}/art?v=#{image.sha256.first(12)}", "A red thing"
    assert_select ".stage__next-boss", 0
    assert_select "[data-boss-live-own-key-value=?]", Bosses::Fighters.key_for(@user.id, second)
  end

  test "the next boss has its own HP and rate from the settings, and the stage says so for a screen reader" do
    BossSetting.current.update!(next_hp: 40, next_hp_per_hour_milli: 2_500)
    second = kill(@first)
    assert_equal [ 40, 2_500 ], [ second.hp, second.hp_per_hour_milli ]

    sign_in_as @user
    get dashboard_path
    assert_select "#stage-boss-summary", text: "Boss at full health, no hits yet, 40 of 40 HP left."
  end

  test "a boss that took over says so on the stage for the next day, naming both, with no end date" do
    BossName.create!(name: "Second rose")
    kill(@first)
    sign_in_as @user
    get dashboard_path
    assert_select "p.stage__announce[role=status]", text: "First fell was defeated. Second rose has appeared."
    assert_select "p.stage__announce.visually-hidden", 0, "it is on the screen, not only for screen readers"

    travel_to(Time.current + 25.hours) do
      get dashboard_path
      assert_select "p.stage__announce", text: ""
    end
  end

  test "there is always a boss on the stage: the ship that kills one never leaves the page without one" do
    kill(@first, user: users(:new_user))
    sign_in_as @user
    get dashboard_path
    assert_select ".stage--none", 0
    assert_select ".stage--in-progress .stage__art", 1
    assert_no_match(/next boss is on its way|A boss is on its way/, response.body)
  end

  test "an empty database says a boss is on its way, and still shows the prize and the next step" do
    Boss.delete_all
    sign_in_as @user
    get dashboard_path
    assert_select ".stage--none .stage__none", text: "A boss is on its way."
    assert_select ".stage__arena", 0
  end

  test "the poll endpoint serves the new boss with the viewer's own key, as soon as it has spawned" do
    sign_in_as @user
    second = kill(@first)
    get boss_fighters_path
    json = response.parsed_body

    assert_equal [ second.id, second.name, 100, "in_progress" ], json.values_at("boss_id", "boss_name", "health_percent", "state")
    assert_equal Bosses::Fighters.key_for(@user.id, second), json["own_key"]
    assert_equal "Ship a project to land your first hit.", json["damage_text"], "the 'you dealt' sentence belongs to the new boss"
    assert_not json.key?("next_boss_text")
  end

  test "the landing page's boss data is the new boss's HP once it spawns" do
    BossSetting.current.update!(next_hp: 40)
    kill(@first)
    get "/"
    assert_response :success
    assert_equal "40/40", ApplicationController.helpers.landing_boss[:label]
  end

  # ---- the boss pictures ----

  test "a boss's picture is public as soon as it is live (it is the stage's own picture); a boss without one is a plain 404, the page uses the built-in art" do
    make_boss_image
    second = kill(@first)
    assert_not_nil second.boss_image_id

    get second.art_path
    assert_response :success
    assert_equal "image/webp", response.media_type
    get "/bosses/#{@first.id}/art"
    assert_response :not_found
  end

  # ---- ships ----

  test "ships hit the boss that is live: a ship after the spawn does not touch the fallen boss, and your damage reads the new boss" do
    second = kill(@first)
    travel_to(Time.current + 1.minute) { ship_damage(@user, 2 * HOUR, on: Time.current, multiplier_milli: 1_000) }
    assert_equal 3 * HOUR, Bosses::Damage.for(@first.reload)
    assert_equal 2 * HOUR, Bosses::Damage.for(second.reload)
    assert_equal 2 * HOUR, Bosses::Damage.for_user(second, @user)
  end
end
