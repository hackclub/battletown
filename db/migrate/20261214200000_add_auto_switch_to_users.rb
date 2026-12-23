# What Projects::AutoSwitch needs to remember about a player's active project.
#
#   active_project_chosen_at     when the player last tapped Make active (or Switch back): a sync that started before it, or ends within
#                                10 minutes of it, never switches the project on its own
#   active_choice_unsynced       true from that tap until the first sync that started after it has run (that sync only catches up on
#                                time coded before the tap, so it never switches either)
#   auto_switched_from/to_project_id, auto_switched_at
#                                the one automatic switch not yet shown to the player (the toast "Now on ..., because you started coding
#                                on it", with a way back). Cleared when shown and when the player switches by hand.
class AddAutoSwitchToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :active_project_chosen_at, :datetime
    add_column :users, :active_choice_unsynced, :boolean, default: false, null: false
    add_column :users, :auto_switched_at, :datetime
    # Plain ids, no foreign keys: a project that is deleted just makes the notice find nothing (AutoSwitchNotice), and a user must never be
    # touched by a project's deletion.
    add_column :users, :auto_switched_from_project_id, :bigint
    add_column :users, :auto_switched_to_project_id, :bigint
  end
end
