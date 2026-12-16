# Fake players and ships for the docs media (ship_capture.py). Run with:
#   DATABASE_URL=postgres:///battletown_docs_media_ship bin/rails runner script/docs_media/ship_seed.rb
# Safe to run again: it only makes what is missing. Development only, and never against battletown_development.
abort "development only" unless Rails.env.development?
abort "refusing to run against battletown_development" if ActiveRecord::Base.connection_db_config.database == "battletown_development"

SHOTS = Rails.root.join("tmp/docs_media/shots")
abort "run script/docs_media/ship_make_screens.py first (it makes #{SHOTS})" unless SHOTS.join("moon-garden-1.png").exist?

def person!(uid, name, email, status: "verified", prize: "pinecil", signed_up: 40, pace: 60)
  first, last = name.split(" ", 2)
  user = User.find_by(hca_uid: uid) || User.from_hca_claims!({ "sub" => uid, "name" => name, "email" => email, "verification_status" => status, "ysws_eligible" => status == "verified" },
                                                              referral_source: nil, draft: nil)
  user.update_columns(display_name: name, first_name: first, last_name: last, email: email, verification_status: status, ysws_eligible: status == "verified",
                      created_at: signed_up.days.ago, signed_up_on: Date.current - signed_up, onboarded_at: user.onboarded_at || signed_up.days.ago, onboarding_step: 6,
                      prize_key: prize, project_kind: "game", coding_days: 5, coding_time: "17:30", coding_experience: "few", pace_minutes: pace, time_zone: "UTC",
                      verification_checked_at: Time.current)
  user.reload
end

def code!(user, key, date, seconds, name)
  HourEntry.find_or_create_by!(user_id: user.id, idempotency_key: "docs:#{key}") do |e|
    e.assign_attributes(local_date: date, seconds: seconds, source: "manual", note: "docs seed", hackatime_project: name, recorded_at: Time.current)
  end
end

def project!(user, name, hackatime:, kind: "game", **attrs)
  project = user.projects.find_by(name: name) || Project.create!(user: user, name: name, kind: kind, **attrs)
  project.update!(attrs) if attrs.any?
  project.hackatime_links.find_or_create_by!(user_id: user.id, hackatime_project: hackatime) { |l| l.link_method = "manual" }
  project
end

def screenshot!(ship, files)
  files.each_with_index do |file, i|
    next if ship.images.where(position: i + 1).exists?
    done = ShipImages::Processor.call(File.open(SHOTS.join(file)), thumbnail: true)
    ShipImage.create!(ship: ship, user_id: ship.user_id, position: i + 1, content: done.content, width: done.width, height: done.height, byte_size: done.byte_size,
                      sha256: done.sha256, thumb: done.thumb, alt: "A screenshot of #{ship.project.name}")
  end
end

def ship!(project, desc:, repo:, demo:, files: nil, tutorial: false, made_own: nil, quests: [])
  files ||= %w[1 2].map { |n| "#{project.name.parameterize}-#{n}.png" }
  attrs = { description: desc, repo_url: repo, demo_url: demo, tutorial_based: tutorial, made_it_own: made_own, confirmations: { "readme" => true, "playable" => true } }
  ship = Ships::Submit.call(project: project, attributes: attrs, submit: true, project_attributes: { repo_url: repo, demo_url: demo, based_on_tutorial: tutorial },
                            after_save: ->(s) { screenshot!(s, files) })
  abort "ship for #{project.name} not saved: #{ship.errors.full_messages.to_sentence} #{project.errors.full_messages.to_sentence}" unless ship.persisted?
  ship
end

reviewer = person!("dev-user", "Jordan Reyes", "jordan.reyes@example.com", signed_up: 200)
mira = person!("dev-none", "Mira Chen", "none@example.com", prize: "pinecil")
today = Hours::Days.today("UTC")

# ---- Quests for today (one of each difficulty, titles of at most 22 characters)
[ [ "Make some noise", "easy", "Add a sound effect or music to your project." ],
 [ "Weather report", "medium", "Make the weather change something in your project." ],
 [ "Fortune cookie", "hard", "Hide a fortune cookie that gives a random message." ] ].each do |title, difficulty, text|
  Quest.find_or_create_by!(starts_on: today, title: title) { |q| q.difficulty = difficulty; q.description = text }
end

# ---- Streak: Mira coded about an hour on each of the last ten days, on projects that are shipped below
# (settled days only: the days before the last two, so the streak bonus pays on the approved ship)
(2..8).each { |n| code!(mira, "gen-#{n}", today - n, 3600, "moon-garden") }
# Moon Garden: approved, with a streak bonus
garden = project!(mira, "Moon Garden", hackatime: "moon-garden", kind: "website", repo_url: "https://github.com/octo/moon-garden", demo_url: "https://octo.github.io/moon-garden", idea: "A calm page where plants grow while you watch the moon.")
unless garden.ships.exists?
  ship = ship!(garden, desc: "A calm website where plants grow as the moon moves across the sky. You can water the plants and each one blooms in its own color. I made all of the art myself.",
                       repo: "https://github.com/octo/moon-garden", demo: "https://octo.github.io/moon-garden")
  ship.update_columns(submitted_at: (ship.window_end_date + 1).in_time_zone("UTC").change(hour: 12))
end


def decide_approve!(ship, reviewer, hours: nil, reason: nil, technical: nil)
  return unless ship.status_submitted?
  seconds = hours ? (hours * 3600).to_i : ship.coded_seconds
  Ships::Approve.call(ship: ship, reviewer: reviewer, approved_seconds: seconds, reduction_reason: reason, technical_features: technical)
end
decide_approve!(garden.ships.order(:id).last, reviewer, technical: "Plants grow with a small physics loop and the moon path is drawn on a canvas.")

# Pixel Dungeon: approved, but the reviewer approved fewer hours than were coded
(9..11).each { |n| code!(mira, "pix-#{n}", today - n, 3600, "pixel-dungeon") }
dungeon = project!(mira, "Pixel Dungeon", hackatime: "pixel-dungeon", repo_url: "https://github.com/octo/pixel-dungeon", demo_url: "https://octo.itch.io/pixel-dungeon", idea: "A dungeon crawler in 16 colors.")
unless dungeon.ships.exists?
  ship = ship!(dungeon, desc: "A small dungeon crawler. You walk through rooms, fight slimes and pick up keys. It has three levels and a boss.", repo: "https://github.com/octo/pixel-dungeon",
                        demo: "https://octo.itch.io/pixel-dungeon", tutorial: true, made_own: "I followed a tutorial for the movement and the map. Then I wrote the slimes, the keys, the three levels and the boss fight myself, and I drew all of the tiles.")
  ship.update_columns(submitted_at: (ship.window_end_date + 1).in_time_zone("UTC").change(hour: 12))
end
decide_approve!(dungeon.ships.order(:id).last, reviewer, hours: 2, reason: "Some of the code is taken directly from the tutorial.")

# Weather Bot: waiting for review
(12..13).each { |n| code!(mira, "bot-#{n}", today - n, 2700, "weather-bot") }
bot = project!(mira, "Weather Bot", hackatime: "weather-bot", kind: "tool", repo_url: "https://github.com/octo/weather-bot", demo_url: "https://octo.github.io/weather-bot", idea: "A bot that tells you if you need an umbrella.")
unless bot.ships.exists?
  ship = ship!(bot, desc: "A little web bot that looks up the weather for your city and tells you whether you need an umbrella. You type a city and it answers in plain words.", repo: "https://github.com/octo/weather-bot",
                    demo: "https://octo.github.io/weather-bot", files: %w[weather-bot-1.png])
  ship.update_columns(submitted_at: 3.hours.ago)
end

# Tetris Clone: changes needed
(14..15).each { |n| code!(mira, "tet-#{n}", today - n, 3600, "falling-blocks") }
tetris = project!(mira, "Falling Blocks", hackatime: "falling-blocks", repo_url: "https://github.com/octo/falling-blocks", demo_url: "https://octo.itch.io/falling-blocks", idea: "A falling blocks puzzle with my own pieces.")
unless tetris.ships.exists?
  ship = ship!(tetris, desc: "A falling blocks puzzle game. I made seven new pieces and a combo counter. Rows clear when they are full and the speed goes up every ten rows.", repo: "https://github.com/octo/falling-blocks",
                       demo: "https://octo.itch.io/falling-blocks")
  ship.update_columns(submitted_at: 2.days.ago)
end
fb = tetris.ships.order(:id).last
if fb.status_submitted?
  todos = [ "Add to your README what the game is and how to play it, with a link to your itch.io page",
           "Commit as you work, about once every hour of coding, so the history shows the project growing and not one big upload" ]
  Ships::RequestChanges.call(ship: fb, reviewer: reviewer, todos: todos)
end

# Chat Widget: rejected
code!(mira, "chat-16", today - 16, 3600, "chat-widget")
chat = project!(mira, "Chat Widget", hackatime: "chat-widget", kind: "website", repo_url: "https://github.com/octo/chat-widget", demo_url: "https://octo.github.io/chat-widget", idea: "A chat box you can add to any page.")
unless chat.ships.exists?
  ship = ship!(chat, desc: "A chat box that you can add to a web page. It shows messages and has a send button.", repo: "https://github.com/octo/chat-widget", demo: "https://octo.github.io/chat-widget")
  ship.update_columns(submitted_at: 1.day.ago)
end
cw = chat.ships.order(:id).last
Ships::Reject.call(ship: cw, reviewer: reviewer, reason: "The code is a copy of a tutorial with only the title changed.") if cw.status_submitted?

# Fresh projects for the ship form: coded time, nothing shipped yet. "space game" is Armand's real game (https://github.com/NanoMars/space-game); an older
# seed called it "Space Farm" (Hackatime project "space-farm"), so rename that one in place.
mira.projects.where(name: "Space Farm").update_all(name: "space game", idea: "A space game you can play in the browser.")
HackatimeLink.where(user_id: mira.id, hackatime_project: "space-farm").update_all(hackatime_project: "space-game")
# the old entries keep their old idempotency keys, so drop them and let code! below write the entries again under the new name
HourEntry.where(user_id: mira.id, hackatime_project: [ "space-farm", "space-game" ]).delete_all
[ [ "space game", "space-game", [ [ 1, 5400 ], [ 0, 3600 ] ], "A space game you can play in the browser." ],
 [ "Star Tracker", "star-tracker", [ [ 1, 2400 ], [ 0, 1800 ] ], "See which stars are above you tonight." ],
 [ "Brick Breaker", "brick-breaker", [ [ 1, 3000 ], [ 0, 1800 ] ], "Break bricks with a ball that changes color." ] ].each do |name, ht, days, idea|
  days.each { |back, secs| code!(mira, "fresh-#{ht}-#{back}", today - back, secs, ht) }
  project!(mira, name, hackatime: ht, idea: idea)
end
mira.projects.find_by(name: "space game").make_active! unless mira.projects.where(active: true).exists?

puts "seeded: " + mira.projects.order(:id).map { |p| "#{p.name} (#{p.ships.order(:id).pluck(:status).join(", ")})" }.join("; ")
puts "coins: #{Coins::Balance.total(mira)}"

# ---- Other people: one who has not verified (and has coded enough for the free sticker), one who has coded only a few minutes
User.where(hca_uid: "dev-mira").destroy_all
theo = person!("dev-empty", "Theo Park", "empty@example.com", status: "needs_submission", prize: "free_domain", signed_up: 12)
code!(theo, "theo-1", today - 1, 1500, "robot-arm")
noah = person!("dev-terra-none", "Noah Alvarez", "terra-none@example.com", prize: "free_domain", signed_up: 2)
code!(noah, "noah-1", today, 360, "maze-runner")

# ---- Mira's orders: one waiting for the team and one shipped
def order!(user, key, status:)
  prize = Prize.find(key)
  order = Shop::Purchase.call(user: user, prize_key: key, idempotency_key: "docs-#{key}")
  if order.requires_shipping? && !order.order_address
    OrderAddress.create!(order: order, user: user, recipient_name: user.display_name, line_1: "12 Maple Street", city: "Portland", state: "OR", postal_code: "97201", country: "US")
  end
  if status == "shipped" && order.status == "requested"
    order.update_columns(status: "shipped", created_at: 5.days.ago, shipped_at: 2.days.ago, tracking_carrier: "usps", tracking_number: "9400111899223456789012")
  end
  order
end
order!(mira, "free_domain", status: "shipped")
order!(mira, "credits_3d_printing", status: "requested")
puts "orders: " + mira.orders.map { |o| "#{o.prize_name} #{o.status}" }.join(", ")

# A little more to spend in the Armoury (a ledger adjustment, as the dev coins page makes)
Coins::Ledger.credit(user: mira, amount: 150, kind: "adjustment", note: "Docs media", created_by: "dev:docs", idempotency_key: "docs:coins:150")
puts "coins now: #{Coins::Balance.total(mira)}"

Coins::Ledger.credit(user: theo, amount: 60, kind: "adjustment", note: "Docs media", created_by: "dev:docs", idempotency_key: "docs:coins:theo60")
