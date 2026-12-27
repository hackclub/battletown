# The tutorial guard (projects/battletown/DECISIONS.md, 30 Nov 2026): nobody ships a tutorial, jam or template walkthrough as it is.
# Whether a project is based on one is a declaration the player makes when they ship it, so these columns hold what they said.
#
#   projects.based_on_tutorial   true / false; NULL = never answered (every project today)
#   projects.tutorial_url        the https link to the tutorial; only while based_on_tutorial is true
#   ships.tutorial_based         the snapshot taken when the ship is saved; NULL on every ship before this change (no badge for those)
#   ships.made_it_own            what the player changed or added (free text from a teen, like the description); only while tutorial_based is true
#   ships.tutorial_url           the snapshot of the project's link
#
# Everything is nullable with no default, so this is safe on a populated table: no row is rewritten and nothing is backfilled. The
# length / https / "only with a yes" rules are checks the database enforces too (the models say the same in friendly words). A submitted
# or decided ship that says "yes" must carry an explanation; the minimum length is a tunable (game.yml ships.tutorial_own_min_chars), so the
# database only insists that it is not empty. Reversible: down removes the checks and the columns. The unused projects.guide_key is untouched.
class AddTutorialDeclarationToProjectsAndShips < ActiveRecord::Migration[8.1]
  HTTPS_URL = "'^https://[^[:space:]/?#@]+([/?#][^[:space:]]*)?$'".freeze

  def change
    change_table :projects, bulk: true do |t|
      t.boolean :based_on_tutorial
      t.string :tutorial_url
    end
    change_table :ships, bulk: true do |t|
      t.boolean :tutorial_based
      t.text :made_it_own
      t.string :tutorial_url
    end

    add_check_constraint :projects, "tutorial_url IS NULL OR char_length(tutorial_url::text) <= 300 AND tutorial_url::text ~ #{HTTPS_URL}::text",
                         name: "projects_tutorial_url_check"
    add_check_constraint :projects, "based_on_tutorial IS TRUE OR tutorial_url IS NULL", name: "projects_tutorial_url_needs_yes_check"
    add_check_constraint :ships, "tutorial_url IS NULL OR char_length(tutorial_url::text) <= 300 AND tutorial_url::text ~ #{HTTPS_URL}::text",
                         name: "ships_tutorial_url_check"
    add_check_constraint :ships, "made_it_own IS NULL OR char_length(made_it_own) <= 1000", name: "ships_made_it_own_length_check"
    add_check_constraint :ships, "tutorial_based IS TRUE OR (made_it_own IS NULL AND tutorial_url IS NULL)", name: "ships_tutorial_fields_need_yes_check"
    add_check_constraint :ships,
                         "tutorial_based IS NOT TRUE OR status::text NOT IN ('submitted', 'approved', 'rejected') OR (made_it_own IS NOT NULL AND char_length(btrim(made_it_own)) >= 1)",
                         name: "ships_made_it_own_required_check"
  end
end
