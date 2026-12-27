# Operator tools for ships. Counts only, never a person.
namespace :ships do
  desc "Changes needed never costs a player their hours: frees the changes-needed ships that were marked hours_spent (their boss had already fallen), " \
       "keeping each one's place in that boss's damage and slayer credit (boss_counted). Dry run unless APPLY=1: prints the count it would touch."
  task free_boss_spent_changes_needed: :environment do
    scope = Ship.where(status: "changes_needed", hours_spent: true)
    count = scope.count
    if ENV["APPLY"] == "1"
      Ship.transaction { scope.update_all(hours_spent: false, boss_counted: true) }
      puts "ships:free_boss_spent_changes_needed freed=#{count}"
    else
      puts "ships:free_boss_spent_changes_needed dry_run would_free=#{count} (run again with APPLY=1 to write)"
    end
  end
end
