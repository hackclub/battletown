# Emails typed into the landing page's sign-up box before anyone has an account (Armand, 2026-12-11: store them so we can later follow up with people who
# drop off, and prefill Hack Club Auth with them). One row per address, lower case. Nothing is sent from here: it is only stored.
# `converted_at` / `user_id` are set when that address finishes sign-in (SignupLead.mark_converted).
class CreateSignupLeads < ActiveRecord::Migration[8.1]
  def change
    create_table :signup_leads do |t|
      t.string :email, null: false, limit: 254
      t.string :source, null: false, default: "landing_hero", limit: 40
      t.datetime :first_seen_at, null: false
      t.datetime :last_seen_at, null: false
      t.datetime :converted_at
      t.references :user, foreign_key: { on_delete: :nullify }, index: true
      t.timestamps
    end
    add_index :signup_leads, :email, unique: true
    add_check_constraint :signup_leads, "email = lower(email)", name: "signup_leads_email_lower_check"
  end
end
