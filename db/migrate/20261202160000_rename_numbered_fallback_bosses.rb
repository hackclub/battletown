# Bosses spawned while the admin's name list was empty were called "Boss 3" (the chain number after the word). They are now just "Boss". The number
# stays in its own column, and neither `bosses.name` nor `bosses.number` is unique on the name, so the rename cannot collide with anything.
class RenameNumberedFallbackBosses < ActiveRecord::Migration[8.1]
  def up
    execute "UPDATE bosses SET name = 'Boss' WHERE name ~ '^Boss [0-9]+$'"
  end

  def down
    execute "UPDATE bosses SET name = 'Boss ' || number WHERE name = 'Boss'"
  end
end
