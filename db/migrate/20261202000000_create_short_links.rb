# Short links staff manage in /admin/short_links: /<slug> redirects to a page with utm_* tags added, so a link to share lives in
# the database instead of the code. One new table, nothing else touched, so it is safe to run on deploy (db:prepare).
class CreateShortLinks < ActiveRecord::Migration[8.1]
  def change
    create_table :short_links do |t|
      t.string :slug, limit: 32, null: false
      t.string :utm_source, limit: 32, null: false
      t.string :utm_medium, limit: 32, null: false
      t.string :utm_campaign, limit: 40, null: false
      t.string :utm_content, limit: 60
      t.string :utm_term, limit: 60
      t.string :destination_path, limit: 120, null: false, default: "/"
      t.boolean :active, null: false, default: true
      t.integer :clicks_count, null: false, default: 0
      t.timestamps
    end
    add_index :short_links, :slug, unique: true
    add_check_constraint :short_links, "slug ~ '^[a-z0-9][a-z0-9-]{0,31}$'", name: "short_links_slug_check"
  end
end
