namespace :dev do
  desc "Development only. Mira K (the dev_login?email=one@example.com player) gets what a re-review needs: her Moss Runner project has an earlier ship that came back " \
       "with changes needed (three to-dos, one about her name) and a waiting ship with two quests attached. Safe to run again."
  task mira_demo: :environment do
    abort "dev:mira_demo is for development only." unless Rails.env.development?

    mira = User.find_by(display_name: "Mira K", hca_uid: "dev-one") || abort("Sign in once at /dev_login?email=one@example.com first, so Mira exists.")
    project = mira.projects.find_by(name: "Moss Runner") || Project.create!(user: mira, name: "Moss Runner", kind: "game", status: "active", active: true)
    reviewer = User.find_by(hca_uid: "dev-user") || abort("Sign in once at /dev_login first, so the reviewer exists.")
    todos = [ "Put a first and last name on [Hack Club Auth](#{Rails.configuration.x.hca.issuer}/identity/edit), not a handle. It doesn't have to be your legal name.",
              "Make the demo link open the game", "Add a line to the README on how to play" ]

    waiting = project.ships.where(status: "submitted").order(:id).last
    abort "Mira has no waiting Moss Runner ship to put the earlier one before." unless waiting

    earlier = project.ships.find_by(status: "changes_needed") || Ship.new(user: mira, project: project)
    earlier.assign_attributes(status: "changes_needed", description: "First version of Moss Runner.", repo_url: waiting.repo_url, demo_url: waiting.demo_url, coded_seconds: 3600 * 2,
                              window_start_date: waiting.window_start_date - 6, window_end_date: waiting.window_start_date - 3,
                              daily_seconds: { (waiting.window_start_date - 6).to_s => 3600, (waiting.window_start_date - 5).to_s => 3600 },
                              reviewer: reviewer, reviewed_at: 4.days.ago, submitted_at: 5.days.ago, hackatime_projects: waiting.hackatime_projects,
                              review_todos: todos, todos_done: [], rejection_reason: todos.map { |todo| Ships::TodoText.words(todo) }.join("; ")[0, 1000])
    earlier.save!(validate: false)

    Flipper.enable(:quests) if defined?(Flipper)
    today = Date.current
    [ [ "Add a boss fight", "An enemy that takes more than one hit to beat.", "medium", "Built a three-phase boss in boss.js: it gets faster at 66% and 33% health, with a health bar." ],
      [ "Make it accessible", "Add remappable keys, captions or a colour-blind mode.", "easy", "Added colour-blind palettes and made every key remappable from the settings screen." ] ].each do |title, description, difficulty, note|
      quest = Quest.find_or_initialize_by(title: title).tap { |row| row.assign_attributes(starts_on: today - 30, ends_on: today + 30, description: description, difficulty: difficulty, reward_coins: 10, legacy: false); row.save!(validate: false) }
      ShipQuest.find_or_create_by!(ship: waiting, quest: quest) { |row| row.user_id = mira.id; row.note = note }
    end
    puts "dev:mira_demo ship=#{waiting.id} earlier=#{earlier.id} quests=#{waiting.ship_quests.count}"
  end
end
