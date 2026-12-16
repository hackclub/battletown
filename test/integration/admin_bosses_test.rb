require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/admin_sign_in"

# The chain page (/admin/bosses): the live boss, the next-boss form, the warnings, the history, and "Start the chain".
class AdminBossesTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include AdminSignIn

  # A noon inside week 2 of the event (Fri 20 Nov to Thu 26 Nov 2026), so week 1 (13 to 19 Nov) is "last week".
  NOW = Time.utc(2026, 11, 24, 12)

  def audit_rows(action) = AdminAuditEvent.where(action: action).order(:id).to_a

  test "signed-out visitors and non-admins get the plain 404 and nothing is created" do
    requests = lambda do
      get "/admin/bosses"
      assert_response :not_found
      post "/admin/bosses"
      assert_response :not_found
    end
    requests.call
    sign_in_as users(:onboarded)
    missing = (get("/definitely-not-a-page") && response.body)
    requests.call
    get "/admin/bosses"
    assert_equal missing, response.body
    assert_equal 0, Boss.count
    assert_empty audit_rows("boss_started")
  end

  test "the old weekly-boss routes are gone: no new, edit, update or delete of a boss" do
    boss = make_boss
    as_admin
    [ [ :get, "/admin/bosses/new" ], [ :get, "/admin/bosses/#{boss.id}/edit" ], [ :get, "/admin/bosses/#{boss.id}" ], [ :patch, "/admin/bosses/#{boss.id}" ],
      [ :put, "/admin/bosses/#{boss.id}" ], [ :delete, "/admin/bosses/#{boss.id}" ], [ :get, "/admin/bosses.json" ] ].each do |verb, path|
      send(verb, path, params: { boss: { name: "Hacked", hp: 1 } })
      assert_response :not_found, "#{verb.upcase} #{path}"
    end
    assert_equal [ "Boss 1", 500 ], [ boss.reload.name, boss.hp ]
  end

  test "an admin sees the live boss, its rate in force, last week's hours and the estimate, and the page is no-store" do
    users(:new_user).update!(display_name: "Secret Person")
    live = make_boss(name: "Sir Segfault", hp: 500, hp_per_hour_milli: 10_000, spawned_at: Time.utc(2026, 11, 20))
    ship_damage(users(:new_user), 100 * HOUR, on: Time.utc(2026, 11, 16, 12), boss: nil) # last week: 100 hours shipped, +20% (10% per 50 hours)
    ship_damage(users(:new_user), 10 * HOUR, on: Time.utc(2026, 11, 22, 12), multiplier_milli: 12_000) # this week: 120 HP of damage
    as_admin

    travel_to NOW do
      get "/admin/bosses"
    end

    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "title", text: "Admin bosses - Battletown"
    assert_select "h2#live-boss-title", text: /Sir Segfault\s*Live/
    assert_select ".meter__text", text: "380 of 500 HP"
    assert_select "progress[value='#{380 * 3600}'][max='#{500 * 3600}']"
    assert_select ".admin-facts", text: /Damage rate in force now\s*12 HP per hour shipped/
    assert_select ".admin-facts", text: /Its own base rate\s*10 HP per hour/
    assert_select ".admin-facts", text: /Activity bonus this week\s*\+20%, earned by 100 hours shipped last week/
    assert_select ".admin-facts", text: /Still needs\s*about 31\.7 hours shipped at today's rate/ # 380 HP at 12 HP an hour
    assert_select ".admin-facts", text: /Spawned\s*Fri 20 Nov 2026 00:00 UTC/
    assert_select ".admin-boss-card img.admin-boss-art[src*='placeholder']"
    assert_select "#boss-none-live", 0
    assert_select "#boss-unrecorded", 0
    assert_not_includes response.body, "Secret Person"
    assert_not_includes response.body, users(:new_user).email
    assert_equal live, Boss.live.sole
  end

  test "the live boss's own picture and description are shown" do
    image = make_boss_image(alt: "A boss with a hat")
    make_boss(boss_image: image)
    as_admin
    get "/admin/bosses"
    assert_select ".admin-boss-card img.admin-boss-art[alt=?][src^=?]", "A boss with a hat", "/bosses/#{Boss.live.first.id}/art?v=#{image.sha256.first(12)}"
  end

  test "the tabs link the three pages with counts and mark the current one" do
    make_boss_image
    make_boss_image
    BossName.create!(name: "Gary")
    as_admin
    get "/admin/bosses"
    assert_select "nav.admin-filters[aria-label='Boss chain pages']" do
      assert_select "a[aria-current=page]", text: "Chain"
      assert_select "a[href='/admin/bosses/images']", text: "Pictures (2)"
      assert_select "a[href='/admin/bosses/names']", text: "Names (1)"
    end
  end

  # --- warnings ---

  test "an empty database warns that no boss is live and offers the Start button; no picture and no names warn too" do
    as_admin
    get "/admin/bosses"
    assert_response :success
    assert_select "#boss-none-live", text: /No boss is live/
    assert_select "#boss-none-live form[action='/admin/bosses'][method=post] button, #boss-none-live form[action='/admin/bosses'][method=post] input[type=submit]", text: /Start the chain/
    assert_select "#boss-no-pictures", text: /No picture is switched on.*built-in picture/m
    assert_select "#boss-no-names", text: /The name list is empty.*called "Boss"/m
    assert_select "#boss-unrecorded", 0
    assert_select "p.empty[data-variant=line]", text: /No bosses yet/
  end

  test "with a live boss, an enabled picture and a name the warnings are gone and there is no Start button" do
    make_boss
    make_boss_image
    BossName.create!(name: "Gary")
    as_admin
    get "/admin/bosses"
    assert_select "#boss-none-live", 0
    assert_select "#boss-no-pictures", 0
    assert_select "#boss-no-names", 0
    assert_select "form[action='/admin/bosses'][method=post]", 0
  end

  test "only disabled pictures still warn that none is switched on" do
    make_boss
    make_boss_image(enabled: false)
    as_admin
    get "/admin/bosses"
    assert_select "#boss-no-pictures"
  end

  test "a boss at full damage that is still live is flagged as an unrecorded defeat" do
    boss = make_boss(hp: 10, hp_per_hour_milli: 1000, spawned_at: Time.utc(2026, 11, 13))
    ship_damage(users(:new_user), 10 * HOUR)
    as_admin
    get "/admin/bosses"
    assert_select "#boss-unrecorded", text: /#{Regexp.escape(boss.name)} has taken all its damage but is not recorded as defeated yet/
  end

  # --- Start the chain ---

  test "Start the chain on an empty database creates the first boss from the settings and the pools, and audits it" do
    image = make_boss_image
    BossName.create!(name: "Sir Segfault the Unhandled")
    BossSetting.current.update!(next_hp: 500, next_hp_per_hour_milli: 10_000)
    as_admin

    assert_difference -> { Boss.count }, 1 do
      post "/admin/bosses"
    end
    assert_redirected_to "/admin/bosses"
    boss = Boss.live.sole
    assert_equal "The chain has started: Sir Segfault the Unhandled is live.", flash[:notice]
    assert_equal [ 1, "Sir Segfault the Unhandled", 500, 10_000, image.id ], [ boss.number, boss.name, boss.hp, boss.hp_per_hour_milli, boss.boss_image_id ]
    assert_nil boss.defeated_at

    row = audit_rows("boss_started").sole
    assert_equal [ "Boss", boss.id ], [ row.subject_type, row.subject_id ]
    assert_equal({ "boss_id" => boss.id, "boss_image_id" => image.id, "hp" => 500 }, row.metadata)
    assert_equal users(:onboarded).id, row.actor_id
    assert_no_match(/Segfault/, row.metadata.to_json)
  end

  test "Start the chain with empty pools falls back to the built-in picture and 'Boss'" do
    as_admin
    post "/admin/bosses"
    boss = Boss.live.sole
    assert_equal [ "Boss", nil ], [ boss.name, boss.boss_image_id ]
    assert_equal Boss::PLACEHOLDER_ART, boss.art_path
  end

  test "Start the chain is refused while a boss is live: nothing is created and nothing is audited" do
    live = make_boss
    as_admin
    assert_no_difference -> { Boss.count } do
      post "/admin/bosses"
    end
    assert_redirected_to "/admin/bosses"
    assert_equal "A boss is already live, so there was nothing to start.", flash[:alert]
    assert_equal [ live ], Boss.live.to_a
    assert_empty audit_rows("boss_started")
  end

  test "pressing Start twice makes one boss" do
    as_admin
    post "/admin/bosses"
    post "/admin/bosses"
    assert_equal 1, Boss.count
    assert_equal 1, audit_rows("boss_started").size
  end

  test "Start the chain while the chain lock is busy says so and creates nothing, instead of an error page" do
    as_admin
    stub_method(Bosses::Spawn, :ensure_live, ->(*, **) { raise Bosses::Chain::Busy, "the boss chain is busy" }) do
      assert_no_difference -> { Boss.count } do
        post "/admin/bosses"
      end
    end
    assert_redirected_to "/admin/bosses"
    assert_match(/busy/i, flash[:alert])
    assert_empty audit_rows("boss_started")
  end

  test "Start the chain heals a chain whose newest boss ended with no successor" do
    make_boss(defeated_at: Time.utc(2026, 11, 14))
    as_admin
    assert_difference -> { Boss.count }, 1 do
      post "/admin/bosses"
    end
    assert_equal 2, Boss.live.sole.number
  end

  # --- history ---

  test "the history lists every boss newest first with its facts, aggregate numbers only" do
    first = make_boss(name: "Boss One", hp: 500, hp_per_hour_milli: 10_000, spawned_at: Time.utc(2026, 11, 13), defeated_at: Time.utc(2026, 11, 15, 15, 30))
    make_boss(name: "Boss Two", hp: 800, hp_per_hour_milli: 12_500, spawned_at: Time.utc(2026, 11, 15, 15, 30))
    ship_damage(users(:onboarded), 50 * HOUR, on: Time.utc(2026, 11, 14, 12), boss: first, multiplier_milli: 10_000)
    ship_damage(users(:new_user), 4 * HOUR, on: Time.utc(2026, 11, 16, 12), multiplier_milli: 12_500) # 50 HP on the live boss
    ship_damage(users(:new_user), 3 * HOUR, on: Time.utc(2026, 11, 17, 12), status: "withdrawn", multiplier_milli: 12_500) # does not count
    as_admin
    get "/admin/bosses"

    assert_select "table.admin-table caption", text: /Bosses, newest first \(1 to 2 of 2\)/
    assert_select "tbody tr", 2
    assert_select "tbody tr:first-child th", text: "2. Boss Two"
    assert_select "tbody tr:first-child", text: /Live.*Sun 15 Nov 2026 15:30.*800.*12\.5.*50/m
    assert_select "tbody tr:last-child th", text: "1. Boss One"
    assert_select "tbody tr:last-child", text: /Defeated.*Fri 13 Nov 2026 00:00.*Sun 15 Nov 2026 15:30.*2 days 15 hours 30 minutes.*500.*10.*500/m
    assert_not_includes response.body, users(:onboarded).display_name.to_s if users(:onboarded).display_name.present?
    assert_not_includes response.body, users(:onboarded).email
    assert_not_includes response.body, users(:new_user).email
  end

  test "on a phone the history is a stack of cards, so State and Damage are labelled in every row instead of hidden behind a sideways scroll" do
    make_boss(name: "Boss One", defeated_at: Time.utc(2026, 11, 15))
    make_boss(name: "Boss Two", spawned_at: Time.utc(2026, 11, 15))
    as_admin
    get "/admin/bosses"
    assert_select "table.admin-table[data-variant~=cards]" do
      assert_select "tbody tr", 2
      assert_select "tbody tr th.admin-card__title", 2
      %w[State Spawned\ (UTC) Defeated\ (UTC) Time\ to\ defeat Health\ (HP) Base\ (HP\ per\ hour) Damage\ (HP)].each do |label|
        assert_select "tbody td[data-label=?]", label, 2
      end
      assert_select "thead th", 9 # the headings stay for screen readers and the desktop table
    end
    css = File.read(Rails.root.join("app/assets/tailwind/theme/table.css"))
    assert_includes css, " td[data-label]::before"
    assert_select "table.admin-table[data-variant~=cards]"
    assert_includes css, "[data-variant~=\"cards\"]", "the card layout the table opts into exists"
  end

  test "a boss from before the chain that ended without being defeated is labelled so" do
    make_boss(name: "Old Boss", ended_at: Time.utc(2026, 11, 20))
    make_boss(name: "Boss Two", spawned_at: Time.utc(2026, 11, 20))
    as_admin
    get "/admin/bosses"
    assert_select "tbody tr:last-child", text: /Ended before the chain/
  end

  test "the history is paginated 25 to a page and a silly page number is clamped" do
    28.times do |index|
      spawned = Time.utc(2026, 11, 13) + index.hours
      make_boss(spawned_at: spawned, ended_at: (spawned + 30.minutes unless index == 27))
    end
    as_admin
    get "/admin/bosses"
    assert_select "tbody tr", 25
    assert_select "tbody tr:first-child th", text: "28. Boss 28"
    assert_select "caption", text: /1 to 25 of 28/
    assert_select "nav.admin-pager", text: /Page 1 of 2/

    get "/admin/bosses", params: { page: 2 }
    assert_select "tbody tr", 3
    assert_select "tbody tr:last-child th", text: "1. Boss 1"

    [ "0", "-3", "999999", "abc", "99999999999999999999" ].each do |page|
      get "/admin/bosses", params: { page: page }
      assert_response :success, page
      assert_select "tbody tr"
    end
  end

  test "the list queries never read picture bytes" do
    3.times { |index| make_boss(boss_image: make_boss_image, spawned_at: Time.utc(2026, 11, 13) + index.hours, ended_at: (Time.utc(2026, 11, 13) + (index + 1).hours if index < 2)) }
    as_admin
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/boss_images/i) }
    get "/admin/bosses"
    ActiveSupport::Notifications.unsubscribe(subscriber)
    assert_response :success
    assert_empty statements.grep(/"content"|boss_images\.\*/), "a page read picture bytes: #{statements.grep(/content/).first}"
  end

  test "the page is a bounded number of queries however many bosses there are" do
    as_admin
    count_queries = lambda do
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveRecord::Base.connection.clear_query_cache # the test's connection keeps its query cache between requests, which would hide queries
      get "/admin/bosses"
      ActiveSupport::Notifications.unsubscribe(subscriber)
      queries.size
    end
    image = make_boss_image
    make_boss(boss_image: image, spawned_at: Time.utc(2026, 11, 13), ended_at: Time.utc(2026, 11, 13, 1))
    make_boss(boss_image: image, spawned_at: Time.utc(2026, 11, 13, 1))
    count_queries.call # warm: the first request after sign-in loads things the later ones do not
    few = count_queries.call
    10.times { |index| make_boss(boss_image: image, spawned_at: Time.utc(2026, 11, 12) - index.hours, ended_at: Time.utc(2026, 11, 12) - index.hours + 30.minutes, number: 100 + index) }
    assert_equal few, count_queries.call, "queries grew with the number of bosses"
  end

  # --- the dashboard tile ---

  test "the admin dashboard tile links to the chain and shows the live boss and its HP left" do
    make_boss(name: "Sir Segfault", hp: 500)
    ship_damage(users(:new_user), 5 * HOUR, multiplier_milli: 10_000) # 50 HP
    make_boss_image
    BossName.create!(name: "Gary")
    as_admin
    get admin_overview_path(:program)
    assert_select ".admin-boss", text: /Sir Segfault\s+450 of 500 HP left/
    assert_select "meter.admin-boss__meter[value='450'][max='500']"
    assert_select ".admin-boss__nudge", 0
  end

  test "the dashboard tile warns about no live boss, no pictures and no names" do
    as_admin
    get admin_overview_path(:program)
    assert_select ".admin-boss", text: /No boss is live/
    assert_select ".admin-boss__nudge", text: /No pictures on/
    assert_select ".admin-boss__nudge", text: /No names/
  end

  test "the chain page carries no copy about weeks of bosses, queues or escapes" do
    make_boss
    as_admin
    get "/admin/bosses"
    assert_no_match(/queue|escape|weekly boss|afterglow|Add a boss/i, css_select(".admin-page").text)
    assert_no_match(/Hackclub|hack club|HackClub/, response.body)
  end
end
