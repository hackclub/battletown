require "test_helper"

# The repository questions the warnings ask, with GitHub's answers injected.
class Ships::Warnings::GithubSourceTest < ActiveSupport::TestCase
  FROM = Time.utc(2026, 12, 10)
  SENT = Time.utc(2026, 12, 12, 12)

  def source(&answer) = Ships::Warnings::GithubSource.new(owner: "o", name: "r", window_from: FROM, as_of: SENT, http: answer)
  def json(value) = [ 200, value.to_json ]

  test "commits are the window's, oldest first, every author, read through to the second page" do
    pages = []
    s = source do |path|
      pages << path
      page = path[/page=(\d+)/, 1].to_i
      rows = page == 1 ? Array.new(100) { |i| { "sha" => "a#{i}", "commit" => { "committer" => { "date" => "2026-12-11T10:#{format('%02d', i % 60)}:00Z" }, "message" => "m" } } } : [ { "sha" => "z", "commit" => { "committer" => { "date" => "2026-12-10T09:00:00Z" }, "message" => "first" } } ]
      json(rows)
    end
    commits = s.commits
    assert_equal 101, commits.size
    assert_equal "first", commits.first[:message]
    assert_includes pages.first, "since=2026-12-10T00%3A00%3A00Z"
    assert_includes pages.first, "until=2026-12-12T12%3A00%3A00Z"
  end

  test "an empty repository has no commits, no README and no files, not an unknown answer" do
    s = source { |_path| [ 409, "{}" ] }
    assert_equal [], s.commits
    assert_equal :none, s.head_sha
    assert_equal :none, s.readme
    assert_equal({ paths: [], truncated: false }, s.tree)
  end

  test "the README and the files are read at the newest commit when the ship was sent" do
    seen = []
    s = source do |path|
      seen << path
      if path.include?("/commits") then json([ { "sha" => "abc123" } ])
      elsif path.include?("/readme") then json({ "encoding" => "base64", "content" => Base64.strict_encode64("# Hello\nA game.") })
      else json({ "truncated" => false, "tree" => [ { "type" => "blob", "path" => "a.py" }, { "type" => "tree", "path" => "dir" } ] })
      end
    end
    assert_equal "# Hello\nA game.", s.readme
    assert_equal [ "a.py" ], s.tree[:paths]
    assert(seen.any? { |path| path.include?("/readme?ref=abc123") })
    assert(seen.any? { |path| path.include?("/git/trees/abc123?recursive=1") })
  end

  test "a host that will not answer is nil, a README that is not there is :none" do
    assert_nil source { |_| [ nil, nil ] }.commits
    assert_nil source { |_| [ 403, "{}" ] }.head_sha
    s = source { |path| path.include?("/readme") ? [ 404, "{}" ] : json([ { "sha" => "x" } ]) }
    assert_equal :none, s.readme
  end

  test "releases newer than the moment the ship was sent, and assets added after it, are not there yet" do
    release = { "tag_name" => "v1", "name" => "v1", "draft" => false, "published_at" => "2026-12-11T00:00:00Z",
                "assets" => [ { "name" => "a.exe", "size" => 1, "created_at" => "2026-12-11T00:00:00Z" }, { "name" => "later.exe", "size" => 1, "created_at" => "2026-12-13T00:00:00Z" } ] }
    s = source { |path| path.include?("tags/v1") ? json(release) : (path.include?("tags/v2") ? json(release.merge("published_at" => "2026-12-14T00:00:00Z")) : [ 404, "{}" ]) }
    assert_equal [ "a.exe" ], s.release_by_tag("v1")[:assets].map { |asset| asset[:name] }
    assert_equal :none, s.release_by_tag("v2")
    assert_equal :none, s.release_by_tag("nope")
  end

  test "RepoSource picks GitHub, Codeberg, or nothing by the link" do
    pick = ->(url) { Ships::Warnings::RepoSource.for(url, window_from: FROM, as_of: SENT, http: ->(_) { [ nil, nil ] }, gitea_http: ->(_) { [ nil, nil ] }) }
    assert_instance_of Ships::Warnings::GithubSource, pick.("https://github.com/Octo/Cat")
    assert_equal "octo", pick.("https://github.com/Octo/Cat").owner
    codeberg = pick.("https://codeberg.org/Someone/My.Repo/src/branch/main")
    assert_instance_of Ships::Warnings::GiteaSource, codeberg
    assert_equal [ "Someone", "My.Repo" ], [ codeberg.owner, codeberg.name ]
    assert_instance_of Ships::Warnings::NullSource, pick.("https://gitlab.com/o/r")
    assert_nil pick.("https://gitlab.com/o/r").commits
  end
end
