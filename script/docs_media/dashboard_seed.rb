# Fake, natural-looking data for the docs screenshots of the dashboard and the game. Development only, never against battletown_development.
#   DATABASE_URL=postgres:///battletown_docs_media_dash bin/rails runner script/docs_media/dashboard_seed.rb
# Safe to run again: it only makes what is missing. The coding of TODAY is one ledger row (idempotency key "seed:today"); dashboard_capture.py
# changes its seconds with psql to step through the states of a session.
abort "development only" unless Rails.env.development?
abort "refusing to run against battletown_development" if ActiveRecord::Base.connection_db_config.database == "battletown_development"

ZONE = "America/New_York".freeze
today = Hours::Days.today(ZONE)

user = User.find_by(hca_uid: "dev-user") || User.from_hca_claims!({ "sub" => "dev-user", "name" => "Sam Rivera", "email" => "sam.rivera@example.com", "verification_status" => "verified", "ysws_eligible" => true }, referral_source: nil, draft: nil)
user.update_columns(display_name: "Sam Rivera", first_name: "Sam", last_name: "Rivera", profile_name: "Sam", email: "sam.rivera@example.com", created_at: (today - 4).in_time_zone(ZONE), signed_up_on: today - 4,
                    onboarded_at: user.onboarded_at || Time.current, onboarding_step: 6, prize_key: "tshirt", project_kind: "game", coding_days: 5, coding_time: "18:30", coding_experience: "few", time_zone: ZONE)
user.reload

def code!(user, key, date, seconds, name)
  entry = HourEntry.find_or_initialize_by(user_id: user.id, idempotency_key: "seed:#{key}")
  return unless entry.new_record?

  entry.assign_attributes(local_date: date, seconds: seconds, source: "manual", note: "docs seed", hackatime_project: name, recorded_at: Time.current)
  entry.save!
end

unless user.hackatime_connection
  HackatimeConnection.create!(user: user, hackatime_uid: "9100#{user.id}", access_token: "docs-media-token", scopes: "profile read", connected_at: 5.days.ago, last_synced_at: Time.current)
end

REPO = "https://github.com/NanoMars/space-game".freeze
# The demo project is the real game (the repo is on Armand's account): "space game", Hackatime project "space-game". An older seed called it "Space Farm", so rename that one.
farm = user.projects.find_by(name: "space game") || user.projects.find_by(name: "Space Farm") || Project.create!(user: user, name: "space game", kind: "game", repo_url: REPO, idea: "A space game.")
farm.update!(name: "space game", repo_url: REPO, idea: "A space game.")
HackatimeLink.where(user_id: user.id, hackatime_project: "space-farm").update_all(hackatime_project: "space-game")
HourEntry.where(user_id: user.id, hackatime_project: "space-farm").update_all(hackatime_project: "space-game")
farm.hackatime_links.find_or_create_by!(user_id: user.id, hackatime_project: "space-game") { |link| link.link_method = "manual" }
earlier = user.projects.find_by(name: "Pixel Pals") || Project.create!(user: user, name: "Pixel Pals", kind: "game", idea: "A pet that lives in your terminal.")
earlier.hackatime_links.find_or_create_by!(user_id: user.id, hackatime_project: "pixel-pals") { |link| link.link_method = "manual" }
farm.make_active! unless farm.reload.active?

# Streak: three earlier days of coding on another project (so today's bar starts from nothing), each with its 15-minute mark at 09:00 local, then today.
zone = Hours::Days.zone(ZONE)
[ 3, 2, 1 ].each do |ago|
  date = today - ago
  code!(user, "early-#{ago}", date, 95 * 60, "pixel-pals")
  DayMark.where(user_id: user.id, local_date: date).delete_all
  DayMark.create!(user: user, local_date: date, reached_at: zone.local(date.year, date.month, date.day, 9, 0), source: "sync")
end
code!(user, "today", today, 80 * 60, "space-game")
DayMark.where(user_id: user.id, local_date: today).delete_all
DayMark.create!(user: user, local_date: today, reached_at: zone.local(today.year, today.month, today.day, 10, 5), source: "sync")

# Flags as in production (read from the live site 2026-12-16). Not turned on: dashboard_tour, merch_track, plinko, returning, terra_bonus, terra_path, eligibility_gate, email, nor anything that talks to outside services.
%i[dashboard_v2 earning_boosts quests team ship_screenshots shop_options nps nps_prompt nps_stages].each { |flag| Flipper.enable(flag) }

# GitHub (the fake one, development only): connected, the repository picked.
Github::DevFake.connect!(user)

Coins::Ledger.credit(user: user, amount: 18, kind: "adjustment", note: "docs seed", created_by: "docs:seed", idempotency_key: "docs:seed:coins") if CoinTransaction.where(user_id: user.id).none?

# Today's quests, one of each difficulty.
{ "easy" => [ "Make some noise", "Add a sound effect to your project." ],
  "medium" => [ "Weather report", "Show today's weather somewhere in your project." ],
  "hard" => [ "Fortune cookie", "Add a fortune cookie that gives a new line each click." ] }.each do |difficulty, (title, description)|
  Quest.find_or_create_by!(starts_on: today, difficulty: difficulty) { |quest| quest.title = title; quest.description = description }
end

# Fake players: names and faces from DevSimulator::Looks (generated, no real people; the real Slack sample at tmp/dev_slack is not used here).
raise "tmp/dev_slack exists: it holds real Slack members, move it away or set DEV_SLACK_DIR" if DevSimulator::SlackManifest.entries.any?
DevSimulator::Players.call(count: 12, today: Hours::Days.today("UTC"))
players = DevSimulator.players.order(:id).to_a
unless TeamMembership.exists?(user_id: user.id)
  team = Teams::Crew.create!(user: user, name: "Moon Farmers")
  players.first(2).each { |mate| Teams::Crew.join!(user: mate, token: team.invite_token) unless TeamMembership.exists?(user_id: mate.id) }
end
# A live boss that has taken some hits.
if Bosses::Current.live && Ship.where(user_id: players.map(&:id)).none?
  DevSimulator::Ship.call(mode: "count", count: 4, today: Hours::Days.today("UTC"), hours_min: 2, hours_max: 4)
end
puts "seeded: #{user.display_name}, #{user.projects.count} projects, team #{TeamMembership.where(user_id: user.id).first&.team&.name}, #{players.size} simulated players, boss #{Bosses::Current.live&.name}"

# A second signed-in test person with no team (dev_login?email=mira@example.com signs in as hca_uid "dev-mira"), for the "Start a team" pop-up.
alex = User.find_by(hca_uid: "dev-mira") || User.from_hca_claims!({ "sub" => "dev-mira", "name" => "Alex Kim", "email" => "alex.kim@example.com", "verification_status" => "verified", "ysws_eligible" => true }, referral_source: nil, draft: nil)
alex.update_columns(display_name: "Alex Kim", first_name: "Alex", last_name: "Kim", profile_name: "Alex", created_at: (today - 4).in_time_zone(ZONE), signed_up_on: today - 4,
                    onboarded_at: alex.onboarded_at || Time.current, onboarding_step: 6, prize_key: "tshirt", project_kind: "game", coding_days: 3, coding_time: "17:00", coding_experience: "few", time_zone: ZONE, slack_id: "U0ALEXKIM")
HackatimeConnection.create!(user: alex, hackatime_uid: "9100#{alex.id}", access_token: "docs-media-token", scopes: "profile read", connected_at: 5.days.ago, last_synced_at: Time.current) unless alex.hackatime_connection
