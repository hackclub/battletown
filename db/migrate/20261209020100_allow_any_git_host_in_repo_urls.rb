# A project's (and a ship's) code link may be any https repository link, not only GitHub's. A github.com link keeps its strict owner/repo shape; any other
# host is a lowercase DNS name (no port, no userinfo) with two to six path segments (GitLab subgroups, sourcehut's ~user), no query and no fragment.
class AllowAnyGitHostInRepoUrls < ActiveRecord::Migration[8.1]
  OLD = "repo_url IS NULL OR char_length(repo_url::text) <= 300 AND repo_url::text ~ '^https://github\\.com/[a-z0-9-]{1,39}/(?!\\.+$)[a-z0-9._-]{1,100}$'::text".freeze
  GITHUB = "repo_url ~ '^https://github\\.com/[a-z0-9-]{1,39}/(?!\\.+$)[a-z0-9._-]{1,100}$'".freeze
  OTHER = "(repo_url !~ '^https://([a-z0-9-]+\\.)*github\\.com(/|$)' AND " \
          "repo_url ~ '^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+(/[A-Za-z0-9._~-]+){2,6}$')".freeze
  NEW = "repo_url IS NULL OR char_length(repo_url) <= 300 AND (#{GITHUB} OR #{OTHER})".freeze

  def up
    swap(:projects, "projects_repo_url_check", NEW)
    swap(:ships, "ships_repo_url_check", NEW)
  end

  def down
    swap(:projects, "projects_repo_url_check", OLD)
    swap(:ships, "ships_repo_url_check", OLD)
  end

  private

  def swap(table, name, expression)
    remove_check_constraint table, name: name
    add_check_constraint table, expression, name: name
  end
end
