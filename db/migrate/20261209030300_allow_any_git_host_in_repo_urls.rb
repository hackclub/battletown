# A project's (and a ship's) code link may be any https repository link, not only GitHub's. A github.com link keeps its strict owner/repo shape; any other
# host is a lowercase DNS name (no port, no userinfo) with two to six path segments (GitLab subgroups, sourcehut's ~user), no query and no fragment.
class AllowAnyGitHostInRepoUrls < ActiveRecord::Migration[8.1]
  GITHUB = "repo_url ~ '^https://github\\.com/[a-z0-9-]{1,39}/(?!\\.+$)[a-z0-9._-]{1,100}$'".freeze
  OTHER = "(repo_url !~ '^https://([a-z0-9-]+\\.)*github\\.com(/|$)' AND " \
          "repo_url ~ '^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+(/[A-Za-z0-9._~-]+){2,6}$')".freeze
  NEW = "repo_url IS NULL OR char_length(repo_url) <= 300 AND (#{GITHUB} OR #{OTHER})".freeze

  # Each swap (drop the old check, add the new one NOT VALID) is one short transaction; the full-table scan of VALIDATE CONSTRAINT then runs on its own, taking only a
  # light lock, so a large ships or projects table is not held up while it checks.
  disable_ddl_transaction!

  def up
    [ [ :projects, "projects_repo_url_check" ], [ :ships, "ships_repo_url_check" ] ].each do |table, name|
      transaction do
        remove_check_constraint table, name: name
        add_check_constraint table, NEW, name: name, validate: false
      end
    end
    validate_check_constraint :projects, name: "projects_repo_url_check"
    validate_check_constraint :ships, name: "ships_repo_url_check"
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "rows may now hold links on other git hosts, which the old GitHub-only check would reject"
  end
end
