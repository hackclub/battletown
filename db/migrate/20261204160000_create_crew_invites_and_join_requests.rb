# Crew invites, split in two (flag `team`):
# - team_invites: a personal invite, bound to one invitee. Only that person can join with its token, and joining is immediate.
# - team_join_requests: someone opened the crew's general link; a crew member accepts or declines.
# The crew's own invite_token (teams.invite_token) is unchanged: every link already out there simply becomes a general link, because
# opening it now makes a request instead of joining. No data is converted, so there is nothing to undo for them.
# Also adds the Slack DM kind crew_join_request (about a join request id). The kind lists are written out literally, like the earlier
# kind migrations, so this keeps working if the model constant changes.
class CreateCrewInvitesAndJoinRequests < ActiveRecord::Migration[8.1]
  OLD_KINDS = %w[daily_reminder link_question ship_reminder ship_mvp ship_approved ship_rejected returning_nudge nps_prompt
                 order_shipped order_fulfilled order_cancelled order_refunded].freeze
  NEW_KINDS = %w[crew_join_request].freeze
  CHECKS = { notifications: "notifications_kind_check", notification_preferences: "notification_preferences_kind_check" }.freeze

  def up
    create_table :team_invites do |t|
      t.references :team, null: false, foreign_key: { on_delete: :cascade }
      t.references :inviter, null: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.references :invitee, null: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.string :token, limit: 32, null: false
      t.datetime :expires_at, null: false
      t.datetime :accepted_at
      t.timestamps
      t.index :token, unique: true
      t.check_constraint "char_length(token) >= 16 AND char_length(token) <= 32", name: "team_invites_token_check"
    end

    create_table :team_join_requests do |t|
      t.references :team, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :token, limit: 32, null: false
      t.string :status, limit: 12, null: false, default: "pending"
      t.references :decided_by, foreign_key: { to_table: :users, on_delete: :cascade }
      t.datetime :decided_at
      t.timestamps
      t.index :token, unique: true
      t.check_constraint "char_length(token) >= 16 AND char_length(token) <= 32", name: "team_join_requests_token_check"
      t.index %i[team_id user_id], unique: true, where: "status = 'pending'", name: "index_team_join_requests_one_pending"
      t.check_constraint "status IN ('pending', 'accepted', 'declined')", name: "team_join_requests_status_check"
    end

    replace_checks(OLD_KINDS + NEW_KINDS)
  end

  def down
    CHECKS.each_key { |table| execute "DELETE FROM #{table} WHERE kind IN (#{NEW_KINDS.map { |kind| "'#{kind}'" }.join(', ')})" }
    replace_checks(OLD_KINDS)
    drop_table :team_join_requests
    drop_table :team_invites
  end

  private

  def replace_checks(kinds)
    CHECKS.each do |table, name|
      remove_check_constraint table, name: name
      add_check_constraint table, "kind IN (#{kinds.map { |kind| "'#{kind}'" }.join(', ')})", name: name
    end
  end
end
