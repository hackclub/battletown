# Loads the first week of daily quests (21, three a day) starting tomorrow. Idempotent (Quests::FirstWeek skips titles that exist) and it does not
# turn the `quests` flag on. Rolling back leaves them: some may already have been attached to ships.
class AddFirstWeekOfDailyQuests < ActiveRecord::Migration[8.1]
  def up
    Quests::FirstWeek.call
  end

  def down; end
end
