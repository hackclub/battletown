# Builders for the warning detectors' tests: a Context over a fake repository, no network, no database.
module WarningsSupport
  ZONE = "UTC".freeze

  # `repo` answers what the detectors ask of Ships::Warnings::RepoSource.
  FakeRepo = Struct.new(:owner, :name, :commits, :readme, :tree, :releases_by_tag, :release_list, :latest, keyword_init: true) do
    def host = "github"
    def repo_state = "public"
    def release_by_tag(tag) = releases_by_tag.fetch(tag, :none)
    def latest_release = latest
    def releases = release_list
  end

  module_function

  def commit(at, message = "work") = { sha: SecureRandom.hex(4), at: Time.utc(*at.to_s.split(/[-T:Z ]/).map(&:to_i)), message: message }

  # days: { "2026-12-10" => 3.5 } hours per day
  def context(days: { "2026-12-10" => 4.0 }, commits: [], readme: "x " * 100, tree: nil, repo_url: "https://github.com/o/r", demo_url: nil, ai_seconds: 0,
              releases_by_tag: {}, release_list: [], latest: nil, double_claim: nil, cupid: nil, repo_for: nil)
    daily = days.transform_values { |hours| (hours * 3600).to_i }
    first = Date.parse(days.keys.min)
    source = FakeRepo.new(owner: "o", name: "r", commits: commits, readme: readme, tree: tree, releases_by_tag: releases_by_tag, release_list: release_list, latest: latest)
    Ships::Warnings::Context.new(ship_id: 0, coded_seconds: daily.values.sum, daily_seconds: daily, time_zone: ZONE, window_from: Time.utc(first.year, first.month, first.day),
                                 as_of: Time.utc(2030, 1, 1), ai_seconds: ai_seconds, repo_url: repo_url, demo_url: demo_url, source: source,
                                 repo_for: repo_for || ->(_o, _n) { source }, double_claim: double_claim, cupid: cupid)
  end

  def release(*assets) = { tag: "v1", name: "v1", published_at: Time.utc(2026, 12, 11), assets: assets.map { |name, size| { name: name, size: size || 500_000 } } }
  def tree(*paths, truncated: false) = { paths: paths, truncated: truncated }
end
