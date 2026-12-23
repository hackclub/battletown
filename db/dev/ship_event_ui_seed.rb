# Preview data for the ship event (branch feat/ship-event-ui). Run against a THROWAWAY database only:
#   DATABASE_URL=postgres:///battletown_shipevent_ui bin/rails runner db/dev/ship_event_ui_seed.rb
# Safe to run again. It makes: the dev user (what /dev_login signs in) as an onboarded player with an active project linked to Hackatime, coded time
# over the last week and today, a live boss with fighters, today's quests, a prize goal and the free signup sticker CLAIMED; and a second person
# (/dev_login?email=empty@example.com) who is NEW: 7 minutes coded, free sticker not yet claimed. Flags: exactly the ones production has on.
abort "development only" unless Rails.env.development?
abort "refusing to run against battletown_development" if ActiveRecord::Base.connection_db_config.database == "battletown_development"

Bosses::Seed.call
ShopItems::Seed.call
ShopItems::LiveSnapshot.call unless ShopItem.exists?(key: ShopItems::LiveSnapshot.rows.first[:key])
ShopItems::Seed.attach_placeholder_pictures

# Production's flags, plus the one for this feature.
Features.register_known!
%i[team quests ship_screenshots earning_boosts dashboard_v2 shop_options nps nps_prompt nps_stages].each { |flag| Flipper.enable(flag) }
Flipper.enable(:ship_event) # the event itself: on, as it will be when it starts

def player!(sub:, name:, email:, since:)
  claims = { "sub" => sub, "name" => name, "email" => email, "verification_status" => "verified", "ysws_eligible" => true }
  user = User.find_by(hca_uid: sub) || User.from_hca_claims!(claims, referral_source: nil, draft: nil)
  user.update_columns(created_at: since, signed_up_on: since.to_date, onboarded_at: user.onboarded_at || Time.current, onboarding_step: 6,
                      prize_key: user.prize_key || "tshirt", project_kind: user.project_kind || "game", coding_days: 5, coding_time: "18:30",
                      coding_experience: "few", time_zone: "UTC", dashboard_tour_seen_at: Time.current)
  Hca::DevFake.connect!(user)
  Hca::DevFake.connect_hackatime!(user)
  user.reload
end

def code!(user, key, date, seconds, name)
  HourEntry.find_or_create_by!(user_id: user.id, idempotency_key: "seed:#{key}") do |entry|
    entry.assign_attributes(local_date: date, seconds: seconds, source: "manual", note: "mock seed", hackatime_project: name, recorded_at: Time.current)
  end
end

def project!(user, name, hackatime:)
  project = user.projects.find_by(name: name) || Project.create!(user: user, name: name, kind: "game", idea: "Grow crops on a tiny planet.")
  project.hackatime_links.find_or_create_by!(user_id: user.id, hackatime_project: hackatime) { |link| link.link_method = "manual" }
  project.make_active! unless project.reload.active?
  project
end

# The main player: has been around for two weeks, coded most days, free sticker claimed.
dev = player!(sub: "dev-user", name: "Dev User", email: "dev@example.com", since: 14.days.ago)
today = Hours::Days.today(dev.time_zone)
project!(dev, "Space Farm", hackatime: "space-farm")
{ 9 => 5400, 8 => 4200, 6 => 3900 }.each { |ago, secs| code!(dev, "farm-#{ago}", today - ago, secs, "space-farm") }
farm = dev.projects.find_by(name: "Space Farm")
unless farm.ships.exists?
  ship = Ships::Submit.call(project: farm, attributes: { description: "Built the first version.", repo_url: "https://github.com/octo/space-farm", demo_url: "https://example.com/play", tutorial_based: false }, submit: true)
  ship.update_columns(status: "approved", approved_seconds: ship.coded_seconds, reviewed_at: Time.current)
end
{ 2 => 3600, 1 => 4500, 0 => 2400 }.each { |ago, secs| code!(dev, "farm-#{ago}", today - ago, secs, "space-farm") }
unless Order.exists?(user_id: dev.id, kind: "signup_sticker")
  Order.create!(user: dev, prize_key: Prize.free_signup.key, prize_name: Prize.free_signup.name, coins: 0, kind: "signup_sticker", idempotency_key: "signup_sticker")
end
dev.update_columns(prize_key: "tshirt") if dev.prize_key.blank?

# The new player: 7 of 15 minutes, nothing claimed.
newbie = player!(sub: "dev-empty", name: "Mira K", email: "empty@example.com", since: 1.day.ago)
project!(newbie, "Pixel Dungeon", hackatime: "pixel-dungeon")
code!(newbie, "newbie-0", Hours::Days.today(newbie.time_zone), 7 * 60, "pixel-dungeon")

# Other fighters on the boss.
DevSimulator::Players.call(count: 9, today: today)

# Today's quests, one of each difficulty (Quest#difficulty), live today.
if Quest.daily.where(starts_on: today).none?
  [ [ "easy", "Add a sound effect", "Play a sound when something happens." ], [ "medium", "Make it accessible", "Add one feature for players with low vision." ],
    [ "hard", "Add a duck", "Put a duck somewhere it does not belong." ] ].each do |difficulty, title, text|
    Quest.create!(starts_on: today, title: title, description: text, difficulty: difficulty)
  end
end


# The event: a real row, the prize a real shop item of kind `event` (no picture: the question-mark sticker shows). Starts at the beginning of today and ends
# at the end of Thu Dec 24, Eastern time (so "6 days left" and "Ship 5 hours by Thu, Dec 24").
ShipEvents::Seed.call if defined?(ShipEvents::Seed)
prize = ShopItem.find_by(key: "event_sticker") || ShopItem.create!(key: "event_sticker", name: ShipEvents::PRIZE_NAME,
  description: "A limited-edition sticker, earned during a Battletown event. One per person.", coins: 0, tier: "shop", kind: "event", position: ShopItem.maximum(:position).to_i + 1)
zone = ActiveSupport::TimeZone["America/New_York"]
event = ShipEvent.find_by(key: "ship_week_1") || ShipEvent.create!(key: "ship_week_1", name: "Ship week", starts_at: zone.now.beginning_of_day, ends_at: zone.local(2026, 12, 25),
                                                                   goal_seconds: 5 * 3600, prize_key: prize.key)
Rails.cache.clear

def event_ship!(user, status:, seconds:, n:)
  return if user.ships.where("repo_url LIKE ?", "%event-seed-#{n}").exists?

  project = Project.create!(user: user, name: "Event project #{user.id}-#{n}", kind: "game")
  attributes = { user: user, project: project, status: status, description: "Built a thing", repo_url: "https://github.com/octo/event-seed-#{n}", coded_seconds: seconds,
                 window_start_date: Date.current - 1, window_end_date: Date.current, daily_seconds: { Date.current.iso8601 => seconds }, submitted_at: Time.current }
  attributes[:approved_seconds] = seconds if status == "approved"
  attributes[:reviewed_at] = Time.current if status == "approved"
  Ship.create!(attributes)
end

farm.ships.update_all(submitted_at: 3.days.ago) # the older ship is from before the event, so it counts nothing here
# dev@example.com (what /dev_login signs in): OPEN, 2h 30m shipped (waiting for review).
event_ship!(dev, status: "submitted", seconds: 2 * 3600 + 1800, n: 1)
# mira@example.com: EARNED, 5h shipped and still waiting for review.
mira = player!(sub: "dev-mira", name: "Mira K", email: "mira@example.com", since: 10.days.ago)
project!(mira, "Moon Garden", hackatime: "moon-garden")
code!(mira, "mira-0", Hours::Days.today(mira.time_zone), 3600, "moon-garden")
Order.create!(user: mira, prize_key: Prize.free_signup.key, prize_name: Prize.free_signup.name, coins: 0, kind: "signup_sticker", idempotency_key: "signup_sticker") unless Order.exists?(user_id: mira.id, kind: "signup_sticker")
event_ship!(mira, status: "submitted", seconds: 5 * 3600, n: 2)
# none@example.com: EARNED, 5h approved, not claimed yet.
earner = player!(sub: "dev-none", name: "Noor A", email: "none@example.com", since: 10.days.ago)
project!(earner, "Tide Pool", hackatime: "tide-pool")
code!(earner, "none-0", Hours::Days.today(earner.time_zone), 3600, "tide-pool")
Order.create!(user: earner, prize_key: Prize.free_signup.key, prize_name: Prize.free_signup.name, coins: 0, kind: "signup_sticker", idempotency_key: "signup_sticker") unless Order.exists?(user_id: earner.id, kind: "signup_sticker")
event_ship!(earner, status: "approved", seconds: 5 * 3600, n: 3)
# terra-none@example.com: CLAIMED (an event_sticker order), 5h approved.
claimer = player!(sub: "dev-terra-none", name: "Cal T", email: "terra-none@example.com", since: 10.days.ago)
project!(claimer, "Lava Lamp", hackatime: "lava-lamp")
code!(claimer, "claim-0", Hours::Days.today(claimer.time_zone), 3600, "lava-lamp")
Order.create!(user: claimer, prize_key: Prize.free_signup.key, prize_name: Prize.free_signup.name, coins: 0, kind: "signup_sticker", idempotency_key: "signup_sticker") unless Order.exists?(user_id: claimer.id, kind: "signup_sticker")
event_ship!(claimer, status: "approved", seconds: 5 * 3600, n: 4)
Order.create!(user: claimer, prize_key: prize.key, prize_name: prize.name, coins: 0, kind: "event_sticker", idempotency_key: event.order_key) unless Order.exists?(user_id: claimer.id, kind: "event_sticker")
# empty@example.com: NOTHING SHIPPED, and on a day with no quests (time zone Pacific/Kiritimati, a day ahead of everyone: no quest exists for their today).
newbie.update_columns(time_zone: "Pacific/Kiritimati")

puts "seeded: event=#{event.key} (#{event.starts_at} to #{event.ends_at}), states=#{%w[dev@example.com mira@example.com none@example.com terra-none@example.com empty@example.com].map { |e| u = User.find_by(email: e); [ e, ShipEvents::Progress.for(u)&.state ].join('=') }.join(' ')}"
