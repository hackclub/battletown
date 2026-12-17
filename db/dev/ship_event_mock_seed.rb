# Preview data for the ship-event mock (branch mock/ship-event-ui). Run against a THROWAWAY database only:
#   DATABASE_URL=postgres:///battletown_shipevent_mock bin/rails runner db/dev/ship_event_mock_seed.rb
# Safe to run again. It makes: the dev user (what /dev_login signs in) as an onboarded player with an active project linked to Hackatime, coded time
# over the last week and today, a live boss with fighters, today's quests, a prize goal and the free signup sticker CLAIMED; and a second person
# (/dev_login?email=empty@example.com) who is NEW: 7 minutes coded, free sticker not yet claimed. Flags: exactly the ones production has on.
abort "development only" unless Rails.env.development?
abort "refusing to run against battletown_development" if ActiveRecord::Base.connection_db_config.database == "battletown_development"

Bosses::Seed.call
ShopItems::Seed.call
ShopItems::LiveSnapshot.call unless ShopItem.exists?(key: ShopItems::LiveSnapshot.rows.first[:key])
ShopItems::Seed.attach_placeholder_pictures

# Production's flags, nothing else.
Features.register_known!
%i[team quests ship_screenshots earning_boosts dashboard_v2 shop_options nps nps_prompt nps_stages].each { |flag| Flipper.enable(flag) }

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

puts "seeded: dev-user claimed sticker=#{Order.exists?(user_id: dev.id, kind: 'signup_sticker')}, newbie minutes=#{Shop::StickerUnlock.new(newbie).minutes_done}, quests=#{Quest.daily.where(starts_on: today).count}, flags=#{Flipper.features.select(&:on?).map(&:key).sort.join(',')}"
