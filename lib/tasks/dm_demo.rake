namespace :dev do
  desc "Development only. Fill the local /admin/messages pages with realistic data: about 40 made-up players (with a prize and a project each), the messages intro, " \
       "project_link, commit_reminder, ship_reminder_dm and cheer (two wordings each, cheer with a 10% holdout) and about 300 offers over the last two weeks with " \
       "clicks, conversions and held-out rows. Nothing is sent anywhere. Safe to run again: it replaces its own players and their offers, and sets the wording of " \
       "those five messages back to the demo copy."
  task dm_demo: :environment do
    abort "dev:dm_demo is for development only." unless Rails.env.development?

    random = Random.new(2026_12_09)
    now = Time.current

    # --- the messages, in the voice of the game ---
    # The Save Point pool (config/dm_gifs.yml) each message copies its GIFs from; project_link has none.
    pools = { "intro" => "nudge.pledge_setup", "cheer" => "celebration", "commit_reminder" => "nudge.plugin", "ship_reminder_dm" => "celebration" }
    copy = {
      "intro" => { name: "Intro", trigger: "event:onboarding_completed", counts_toward_caps: false, cooldown_hours: 0, max_sends_per_user: 1, holdout: 0, enabled: true,
                   description: "Sent once at sign-up, before any other engine DM. Carries the Unsubscribe button.",
                   variants: [
                     [ "default", "Hi there, I'll message you here to help you stay on track to get your *{prize}*. If you'd rather I didn't, tap Unsubscribe below.",
                       [ { "label" => "Unsubscribe", "kind" => "action", "action_id" => "unsubscribe" } ] ],
                     [ "friendly", "Welcome to Battletown! I'm the little bot that will nudge you toward your *{prize}*. Not your thing? Tap Unsubscribe and I'll go quiet.",
                       [ { "label" => "Unsubscribe", "kind" => "action", "action_id" => "unsubscribe" } ] ]
                   ] },
      "cheer" => { name: "Cheer", trigger: "event:day_goal_reached", counts_toward_caps: false, cooldown_hours: 20, max_sends_per_user: nil, holdout: 10, enabled: true,
                   description: "A short well done when a player's day crosses the daily goal. The first test: this against no cheer at all.",
                   variants: [
                     [ "progress", "Nice one, {name}! *{hours_today} h* coded today and a *{streak}-day* streak. Keep the boss bleeding.",
                       [ { "label" => "Open the dashboard", "kind" => "link", "url_template" => "{dashboard_url}" } ] ],
                     [ "short", "{hours_today} h in the bank today, {name}. {streak} days running!", [] ]
                   ] },
      "project_link" => { name: "Project link", trigger: "after_sync", counts_toward_caps: true, cooldown_hours: 72, max_sends_per_user: 3, holdout: 0, enabled: true,
                          description: "Asks a player who codes in Hackatime but has no Battletown project linked which project is theirs.",
                          variants: [
                            [ "ask", "Hey {name}, you've been coding on a Hackatime project that isn't linked to Battletown yet. Is *{project_name}* the one you're building? Link it and your hours start counting.",
                              [ { "label" => "Link my project", "kind" => "link", "url_template" => "{projects_url}", "style" => "primary" } ] ],
                            [ "direct", "{name}, your Hackatime hours aren't counting yet: no Battletown project is linked. It takes one tap.",
                              [ { "label" => "Fix it", "kind" => "link", "url_template" => "{projects_url}" } ] ]
                          ] },
      "commit_reminder" => { name: "Commit reminder", trigger: "after_sync", counts_toward_caps: true, cooldown_hours: 24, max_sends_per_user: nil, holdout: 0, enabled: true,
                             description: "Nudges a player who has coded for over an hour since their last commit.",
                             variants: [
                               [ "nudge", "{name}, you've coded *{uncommitted_hours} h* since your last commit. Commit now so it counts toward your ship.",
                                 [ { "label" => "Open my dashboard", "kind" => "link", "url_template" => "{dashboard_url}" } ] ],
                               [ "playful", "Psst, {name}. {uncommitted_hours} h of code and nothing pushed. The boss can't see what you haven't committed.",
                                 [ { "label" => "I've committed", "kind" => "link", "url_template" => "{dashboard_url}", "style" => "primary" } ] ]
                             ] },
      "ship_reminder_dm" => { name: "Ship reminder", trigger: "after_sync", counts_toward_caps: true, cooldown_hours: 48, max_sends_per_user: nil, holdout: 0, enabled: false,
                              description: "Tells a player their unshipped hours are ready to ship. Off while the shared next-step logic is built.",
                              variants: [
                                [ "ship_it", "You've got *{hours_unshipped} h* on *{project_name}* waiting to ship, {name}. Ready?",
                                  [ { "label" => "Ship it", "kind" => "link", "url_template" => "{ship_url}", "style" => "primary" } ] ],
                                [ "prize", "{hours_unshipped} h on {project_name} is a real chunk of your prize, {name}. Ship it and bank the coins.",
                                  [ { "label" => "Open the ship form", "kind" => "link", "url_template" => "{ship_url}" } ] ]
                              ] }
    }

    # --- the players (replaced on every run) ---
    old = User.where("hca_uid LIKE 'dmdemo-%'")
    DmSend.where(user_id: old.select(:id)).delete_all
    Project.where(user_id: old.select(:id)).delete_all
    old.destroy_all

    firsts = %w[Ava Noah Mila Leo Zoe Ivan Nia Omar Lena Kai Rhea Theo Iris Jude Maya Finn Sana Ezra Tara Milo Esme Arlo Nova Remy Isla Cleo Dev Pia Hugo Anya Bram Luz Otis Wren Yara Rafa June Sol Ines Cal]
    lasts = %w[Okafor Lindqvist Moreau Tanaka Alvarez Novak Haddad Brennan Kowalski Mehta Duarte Frost Sato Ibarra Quinn Reyes Holm Barros]
    games = [ "Pixel Forge", "Orbit Garden", "Moss Runner", "Tiny Tavern", "Signal Fire", "Lumen Lab", "Paper Planes", "Echo Cave", "Kite Racer", "Rune Keeper",
              "Soda Bots", "Night Market", "Tidepool", "Clockwork Cats", "Jelly Jump", "Ember Trail", "Cloud Atlas", "Dust Devil", "Glow Worm", "Snow Fort" ]
    prizes = Prize.active.reject(&:free_signup?).first(8)
    prizes = Prize.active if prizes.empty?
    players = 40.times.map do |i|
      name = "#{firsts[i % firsts.size]} #{lasts[(i * 5) % lasts.size]}"
      user = User.create!(hca_uid: "dmdemo-#{i}", email: "dmdemo#{i}@example.com", display_name: name, profile_name: "#{name.split.first.downcase}#{(i * 7) % 90 + 10}",
                          slack_id: "U0DMDEMO#{i.to_s.rjust(3, '0')}", verification_status: "verified", ysws_eligible: true, time_zone: "Eastern Time (US & Canada)",
                          onboarded_at: 20.days.ago, signed_up_on: 20.days.ago.to_date, prize_key: prizes[i % prizes.size]&.key)
      Project.create!(user: user, name: games[i % games.size] + (i >= games.size ? " #{i / games.size + 1}" : ""), kind: User::PROJECT_KINDS[i % User::PROJECT_KINDS.size], status: "active", active: true)
      user
    end

    # --- the messages ---
    messages = copy.to_h do |key, spec|
      message = DmMessage.find_or_initialize_by(key: key)
      message.assign_attributes(name: spec[:name], trigger: spec[:trigger], description: spec[:description], audience: "everyone", counts_toward_caps: spec[:counts_toward_caps],
                                cooldown_hours: spec[:cooldown_hours], max_sends_per_user: spec[:max_sends_per_user], holdout_percent: spec[:holdout], enabled: spec[:enabled],
                                test_started_at: 14.days.ago, winner_variant_id: nil)
      message.save!
      spec[:variants].each do |label, body, buttons|
        variant = message.variants.find_or_initialize_by(label: label)
        variant.update!(body: body, buttons: buttons, weight: 1, active: true, gifs: Dms::Gifs.pool(pools[key]))
      end
      message.variants.where.not(label: spec[:variants].map(&:first)).destroy_all
      [ key, message.reload ]
    end

    # --- about 300 offers over two weeks ---
    # [message key, number of offers, click chance per variant, conversion chance per variant (and for the holdout)]
    plan = {
      "cheer" => [ 130, { "progress" => 0.34, "short" => 0.12 }, { "progress" => 0.72, "short" => 0.69 }, 0.66 ],
      "commit_reminder" => [ 60, { "nudge" => 0.31, "playful" => 0.47 }, { "nudge" => 0.41, "playful" => 0.55 }, 0.38 ],
      "project_link" => [ 45, { "ask" => 0.52, "direct" => 0.38 }, { "ask" => 0.33, "direct" => 0.22 }, 0.0 ],
      "ship_reminder_dm" => [ 25, { "ship_it" => 0.4, "prize" => 0.36 }, { "ship_it" => 0.18, "prize" => 0.15 }, 0.0 ],
      "intro" => [ 40, { "default" => 0.0, "friendly" => 0.0 }, { "default" => 0.0, "friendly" => 0.0 }, 0.0 ]
    }
    made = 0
    plan.each do |key, (count, click_chance, convert_chance, holdout_convert)|
      message = messages.fetch(key)
      count.times do |n|
        user = key == "intro" ? players[n % players.size] : players[random.rand(players.size)]
        subject = key == "intro" ? "intro:#{user.id}" : "demo:#{n}:#{user.id}"
        next if DmSend.exists?(user_id: user.id, dm_message_id: message.id, subject_key: subject)

        assignment = Dms::Assigner.assign(user: user, message: message)
        created = now - random.rand(14 * 24 * 3600) - 90
        vars = Dms::Variables.values(key, user).values.merge("hours_today" => (1 + random.rand(6) * 0.5).to_s, "streak" => (1 + random.rand(9)).to_s)
        attributes = { user: user, dm_message: message, subject_key: subject, vars: vars, created_at: created, updated_at: created, holdout: assignment.holdout? }
        if assignment.holdout?
          converted = holdout_convert.positive? && random.rand < holdout_convert
          DmSend.create!(attributes.merge(status: "held_out", converted_at: (created + 1800 + random.rand(40_000) if converted)))
        else
          variant = assignment.variant || message.variants.first
          roll = random.rand
          status = if roll < 0.93 then "sent" elsif roll < 0.96 then "skipped" elsif roll < 0.985 then "failed" else "queued" end
          row = attributes.merge(dm_variant: variant, status: status, gif_url: (Dms::Gifs.pick(variant.gifs)&.fetch("url") if status == "sent"))
          row[:skip_reason] = status == "skipped" ? "not_delivered" : (status == "failed" ? "user_not_found" : nil)
          if status == "sent"
            sent = created + 60 + random.rand(600)
            row.merge!(sent_at: sent, slack_channel: "D0DEMO#{user.id}", slack_ts: format("%.6f", sent.to_f))
            if random.rand < click_chance.fetch(variant.label, 0)
              row.merge!(clicks: 1 + (random.rand < 0.2 ? 1 : 0), clicked_at: sent + 120 + random.rand(7200))
            end
            row.merge!(converted_at: sent + 1800 + random.rand(40_000)) if random.rand < convert_chance.fetch(variant.label, 0)
            row.merge!(opted_out_at: sent + 300, acted_at: sent + 300, action: "unsubscribe") if key == "intro" && random.rand < 0.06
          end
          DmSend.create!(row)
        end
        made += 1
      end
    end

    # The dev admin can try "Send test to me" (it will say the server is not connected to Slack: there is no token here).
    User.find_by(hca_uid: "dev-user")&.update!(slack_id: "U0DEVADMIN")
    puts "dev:dm_demo made #{players.size} players, #{messages.size} messages and #{made} offers. Sign in as the dev admin (ADMIN_HCA_UIDS=dev-user) and open /admin/messages."
  end
end
