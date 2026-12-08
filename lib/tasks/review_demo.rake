namespace :dev do
  desc "Development only. Fill the local review queue with COUNT (default 50) waiting ships from made-up players: varied names, hours, coloured screenshots, " \
       "usernames, some update ships (an earlier approved ship on the same project) and some sharing a repository (a blocker). Safe to run again; it replaces its own players."
  task :review_demo, [ :count ] => :environment do |_task, args|
    abort "dev:review_demo is for development only." unless Rails.env.development?

    require "vips"
    count = (args[:count].presence || 50).to_i
    users = User.where("hca_uid LIKE 'demo-%'")
    ImageStore.delete_rows(ShipImage.where(user_id: users.select(:id)))
    Ship.where(user_id: users.select(:id)).delete_all
    Project.where(user_id: users.select(:id)).delete_all
    users.destroy_all

    firsts = %w[Ava Noah Mila Leo Zoe Ivan Nia Omar Lena Kai Rhea Theo Iris Jude Maya Finn Sana Ezra Tara Milo Esme Arlo Nova Remy Isla]
    lasts = %w[Okafor Lindqvist Moreau Tanaka Alvarez Novak Haddad Brennan Kowalski Mehta Duarte Frost Sato Ibarra Quinn Reyes Holm Barros]
    games = [ "Pixel Forge", "Orbit Garden", "Moss Runner", "Tiny Tavern", "Signal Fire", "Lumen Lab", "Paper Planes", "Echo Cave", "Kite Racer", "Rune Keeper",
             "Soda Bots", "Night Market", "Tidepool", "Clockwork Cats", "Jelly Jump", "Ember Trail", "Cloud Atlas", "Dust Devil", "Glow Worm", "Snow Fort" ]
    kinds = %w[game website tool]
    colour = ->(i) { h = (i * 47) % 360; [ 0.5, 0.6, 0.8 ].then { |_| Vips::Image.black(1000, 600).new_from_image(hsv(h)).write_to_buffer(".webp") } }
    def hsv(h)
      c = 0.55; x = c * (1 - ((h / 60.0) % 2 - 1).abs); m = 0.3
      r, g, b = case (h / 60) when 0 then [ c, x, 0 ] when 1 then [ x, c, 0 ] when 2 then [ 0, c, x ] when 3 then [ 0, x, c ] when 4 then [ x, 0, c ] else [ c, 0, x ] end
      [ r + m, g + m, b + m ].map { |v| (v * 255).round }
    end
    zone = "Eastern Time (US & Canada)"
    shared = nil
    made = 0
    count.times do |i|
      name = "#{firsts[i % firsts.size]} #{lasts[(i * 3) % lasts.size]}"
      user = User.create!(hca_uid: "demo-#{i}", email: "demo#{i}@example.com", display_name: name, profile_name: "#{name.split.first.downcase}#{(i * 7) % 90 + 10}",
                          slack_id: (i.even? ? "U0DEMO#{i.to_s.rjust(3, '0')}" : nil), verification_status: (i % 11 == 10 ? "pending" : "verified"), ysws_eligible: true,
                          time_zone: zone, onboarded_at: 3.days.ago, signed_up_on: 20.days.ago.to_date)
      project = Project.create!(user: user, name: "#{games[i % games.size]}#{i >= games.size ? " #{i / games.size + 1}" : ''}", kind: kinds[i % 3], status: "active", active: true)
      days = 1 + (i * 5) % 6
      secs = ->(d) { ((0.5 + ((i + d) * 37 % 40) / 20.0) * 3600).round / 900 * 900 }
      daily = (0...days).to_h { |d| [ (Date.new(2026, 11, 20) + d + (i % 5)).to_s, [ secs.call(d), 900 ].max ] }
      start = Date.parse(daily.keys.first); finish = Date.parse(daily.keys.last)
      repo = "https://github.com/demo-#{user.id}/#{project.name.parameterize}"
      repo = shared if i % 12 == 5 && shared
      shared = repo if i % 12 == 0
      if i % 4 == 1
        earlier = Ship.new(user: user, project: project, status: "approved", description: "First version of #{project.name}.", repo_url: repo, coded_seconds: 3600 * 2,
                           window_start_date: start - 8, window_end_date: start - 6, daily_seconds: { (start - 8).to_s => 3600, (start - 7).to_s => 3600 },
                           approved_seconds: 3600 * 2, reviewer: User.find_by(hca_uid: "dev-user"), reviewed_at: start.to_time - 4.days, submitted_at: start.to_time - 5.days,
                           hackatime_projects: [ project.name.parameterize ])
        earlier.save!(validate: false)
      end
      # Every sixth ship is over a third AI (auto-reject); the rest cycle through 20% AI (deflated), 35% art with Lapse (over the cap), 12% art (within it) and no figures.
      total = daily.values.sum
      share = ->(part) { (total * part / 900).round * 900 }
      ai_art = case i % 6 when 5 then [ share.(0.4), 0, 0 ] when 0 then [ share.(0.2), 0, 0 ] when 1 then [ 0, share.(0.35), share.(0.15) ] when 2 then [ 0, share.(0.12), 0 ] else [ nil, nil, nil ] end
      ship = Ship.new(user: user, project: project, status: "submitted", description: "#{project.name}: #{i % 4 == 1 ? 'new levels, a settings page and a faster renderer' : 'a first playable version with menus and saving'}.",
                      repo_url: repo, demo_url: "https://example.com/demo-#{i}", coded_seconds: daily.values.sum, window_start_date: start, window_end_date: finish,
                      daily_seconds: daily, submitted_at: (20 + i * 17).minutes.ago - (i % 7).hours, hackatime_projects: [ project.name.parameterize ], tutorial_based: (i % 9 == 4 ? true : false), ai_coding_seconds: ai_art[0], art_seconds: ai_art[1], lapse_seconds: ai_art[2],
                      tutorial_url: (i % 9 == 4 ? "https://example.com/tutorial" : nil), made_it_own: (i % 9 == 4 ? "Followed the guide for the basics, then added my own levels, art and a score system." : nil))
      ship.save!(validate: false)
      bytes = colour.call(i)
      ShipImage.create!(ship: ship, user_id: user.id, position: 1, content: bytes, width: 1000, height: 600, byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes), alt: "Screenshot", hack_club_consent_at: Time.current)
      (i % 2).zero? && (1 + i % 2).times do |extra|
        more = colour.call(i + 7 * (extra + 1))
        ShipImage.create!(ship: ship, user_id: user.id, position: extra + 2, content: more, width: 1000, height: 600, byte_size: more.bytesize, sha256: Digest::SHA256.hexdigest(more), alt: "Screenshot #{extra + 2}", hack_club_consent_at: Time.current)
      end
      made += 1
    end
    # Quests on, with two quests attached to a few waiting ships, each with the player's own words about what they did for it.
    Flipper.enable(:quests) if defined?(Flipper)
    today = Date.current
    quests = [ [ "Add a boss fight", "An enemy that takes more than one hit to beat.", "medium" ], [ "Make it accessible", "Add remappable keys, captions or a colour-blind mode.", "easy" ] ].map do |title, description, difficulty|
      Quest.find_or_initialize_by(title: title).tap { |quest| quest.assign_attributes(starts_on: today - 30, ends_on: today + 30, description: description, difficulty: difficulty, reward_coins: 10, legacy: false); quest.save!(validate: false) }
    end
    notes = { "Add a boss fight" => [ "Built a three-phase boss in boss.js: it gets faster at 66% and 33% health, and I added a health bar. The attack patterns are in patterns.json.",
                                      "Wrote the boss as a state machine, then spent most of the time tuning damage numbers so a first run is hard but fair." ],
              "Make it accessible" => [ "Added colour-blind palettes (3 options) and made every key remappable from the settings screen. Tested with a screen reader too." ] }
    Ship.where(status: "submitted").joins(:user).where("users.hca_uid LIKE 'demo-%'").order(:id).limit(4).each_with_index do |waiting, n|
      ShipQuest.where(ship_id: waiting.id).delete_all
      quests.first(n.even? ? 2 : 1).each do |quest|
        note = notes.fetch(quest.title)[n % notes.fetch(quest.title).size]
        note = notes.fetch("Make it accessible").first if n == 3 # the one deliberate mismatch: a boss-fight quest with an accessibility note, to test the reviewer catching it
        ShipQuest.create!(ship: waiting, quest: quest, user_id: waiting.user_id, note: note)
      end
    end
    puts "dev:review_demo ships=#{made} waiting=#{Ship.waiting.count}"
  end
end
