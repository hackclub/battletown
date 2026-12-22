require "test_helper"

# The pre-ship warnings, tested on what happened to real ships between 2026-12-08 and 12-21 (`rake ships:backtest_warnings` runs the same detectors over every
# decided ship in production). Each case is named by its ship's number and holds that ship's real shape: its coded hours per day, the number and timing of its
# commits, its README's length, its link, what its repository held. No names, links or text of any player. Two kinds of case, both required:
#   - a ship a reviewer SENT BACK for the fault: the detector must warn;
#   - a ship a reviewer APPROVED: the detector must stay quiet.
# Misses the backtest found (ships 82, 93 and 115 for commit cadence, most AI rejections whose Hackatime AI figure was 0) are not locked in here.
class Ships::WarningsTest < ActiveSupport::TestCase
  W = Ships::Warnings

  FakeRepo = Struct.new(:owner, :name, :commits, :readme, :tree, :releases_by_tag, :release_list, :latest, keyword_init: true) do
    def host = "github"
    def repo_state = "public"
    def release_by_tag(tag) = releases_by_tag.key?(tag) ? releases_by_tag[tag] : :none
    def latest_release = latest
    def releases = release_list
  end

  # days: { "2026-12-10" => 4.0 } coded hours per local day (UTC here). commits: [Time]. A hash {at:, message:} is kept as it is.
  def context(days: { "2026-12-10" => 4.0 }, commits: [], readme: "word " * 100, tree: nil, demo_url: nil, ai_seconds: 0, coded_seconds: nil,
              releases_by_tag: {}, release_list: [], latest: nil, double_claim: nil, cupid: nil, repo_url: "https://github.com/o/r")
    daily = days.transform_values { |hours| (hours * 3600).to_i }
    first = Date.parse(days.keys.min)
    list = commits.map { |commit| commit.is_a?(Hash) ? commit : { sha: SecureRandom.hex(4), at: commit, message: "work" } }
    source = FakeRepo.new(owner: "o", name: "r", commits: list, readme: readme, tree: tree, releases_by_tag: releases_by_tag, release_list: release_list, latest: latest)
    W::Context.new(ship_id: 0, coded_seconds: coded_seconds || daily.values.sum, daily_seconds: daily, time_zone: "UTC", window_from: Time.utc(first.year, first.month, first.day),
                   as_of: Time.utc(2030, 1, 1), ai_seconds: ai_seconds, repo_url: repo_url, demo_url: demo_url, source: source, repo_for: ->(_owner, _name) { source },
                   double_claim: double_claim, cupid: cupid)
  end

  def at(day, hour) = Time.utc(2026, 12, day.to_i, 0, 0, 0) + (hour * 3600).round
  # n commits evenly from `from` to `to` (hours since midnight of `day`)
  def spread(day, from, to, n) = n == 1 ? [ at(day, from) ] : (0...n).map { |i| at(day, from + (to - from) * i / (n - 1.0)) }

  def release(*assets) = { tag: "v1", name: "v1", published_at: Time.utc(2026, 12, 11), assets: assets.map { |name, size| { name: name, size: size || 3_000_000 } } }
  def tree(*paths, truncated: false) = { paths: paths, truncated: truncated }

  def status(detector, **options) = detector.call(context(**options))
  def assert_warns(result, reason = nil, key: :reason)
    assert_predicate result, :warn?, "expected a warning, got #{result.status} #{result.facts}"
    assert_equal reason, result.facts[key], result.facts.to_s if reason
  end
  def assert_quiet(result) = assert_predicate(result, :ok?, "expected no warning, got #{result.status} #{result.facts}")

  # ---- commit cadence -------------------------------------------------------------------------------------------------------------------------

  test "commit cadence warns for the ships sent back for not committing as they worked" do
    # ship 24: 4 h in one day, 7 commits in 20 minutes
    assert_warns status(W::CommitCadence, days: { "2026-12-12" => 4.04 }, commits: spread(12, 10, 10.36, 7)), "burst"
    # ship 119: 3 h, one early commit, then 16 within the last quarter hour
    assert_warns status(W::CommitCadence, days: { "2026-12-19" => 3.09 }, commits: [ at(19, 9) ] + spread(19, 13.63, 13.88, 16)), "burst"
    # ship 106: 18 h over nine days, 4 commits in 15 minutes
    days = { "2026-12-11" => 0.14, "2026-12-12" => 0.8, "2026-12-13" => 4.88, "2026-12-14" => 3.7, "2026-12-15" => 1.31, "2026-12-16" => 0.53, "2026-12-17" => 0.62, "2026-12-18" => 2.58, "2026-12-19" => 3.36 }
    assert_warns status(W::CommitCadence, days: days, commits: spread(19, 15, 15.26, 4)), "burst"
    # ship 42 (sent back, approved on its second look): 4.7 h over five days, 10 commits in half an hour on the last day
    assert_warns status(W::CommitCadence, days: { "2026-12-14" => 1.05, "2026-12-15" => 1.13, "2026-12-17" => 2.0, "2026-12-18" => 0.26, "2026-12-19" => 0.28 }, commits: spread(19, 20, 20.57, 10)), "burst"
    # ship 99: 14 h over four days, 8 commits (one every 5 h)
    assert_warns status(W::CommitCadence, days: { "2026-12-16" => 2.17, "2026-12-17" => 4.1, "2026-12-18" => 4.87, "2026-12-19" => 3.03 }, commits: spread(16, 0, 43, 8).map { |t| t + 8.hours }), "too_few"
    # ships 15 and 22: one commit for the whole window
    assert_warns status(W::CommitCadence, days: { "2026-12-11" => 2.68, "2026-12-12" => 5.36 }, commits: [ at(12, 2) ]), "one_commit"
    assert_warns status(W::CommitCadence, days: { "2026-12-12" => 0.38, "2026-12-13" => 1.18 }, commits: [ at(13, 12) ]), "one_commit"
    # ships 3, 48, 53, 81: hours and no commits at all
    assert_warns status(W::CommitCadence, days: { "2026-12-03" => 0.08, "2026-12-04" => 2.12, "2026-12-05" => 0.07 }), "no_commits"
    assert_warns status(W::CommitCadence, days: { "2026-12-14" => 1.57, "2026-12-15" => 2.45, "2026-12-16" => 3.11, "2026-12-17" => 2.89, "2026-12-18" => 0.65 }), "no_commits"
  end

  test "commit cadence warns for a first commit long after the work began (ship 32: 12 h over a week, 23 commits all on the last day)" do
    days = { "2026-12-06" => 3.28, "2026-12-07" => 2.47, "2026-12-08" => 0.07, "2026-12-09" => 0.6, "2026-12-10" => 2.96, "2026-12-11" => 0.68, "2026-12-12" => 1.87 }
    assert_warns status(W::CommitCadence, days: days, commits: spread(12, 1, 14.9, 23)), "uncommitted_days"
  end

  test "commit cadence stays quiet for the approved ships" do
    # ship 62: 10 h over four days, 10 commits, nearly one an hour
    assert_quiet status(W::CommitCadence, days: { "2026-12-15" => 2.99, "2026-12-16" => 1.83, "2026-12-17" => 4.22, "2026-12-18" => 1.39 },
                        commits: [ at(15, 14), at(16, 9), at(16, 15), at(17, 8), at(17, 11), at(17, 15), at(17, 19), at(18, 10), at(18, 14), at(18, 17) ])
    # ship 71: 5 h over two days a week apart, 6 commits
    assert_quiet status(W::CommitCadence, days: { "2026-12-11" => 2.45, "2026-12-16" => 2.77 }, commits: [ at(11, 3), at(11, 5), at(11, 9), at(16, 2), at(16, 4), at(16, 8) ])
    # ships 87, 88, 96: two to three hours in a day, 8 or 9 commits spread over most of it
    assert_quiet status(W::CommitCadence, days: { "2026-12-18" => 2.1 }, commits: spread(18, 6, 12.2, 8))
    assert_quiet status(W::CommitCadence, days: { "2026-12-18" => 2.87 }, commits: spread(18, 14, 17.7, 4) + spread(18, 18, 18.9, 5))
    # ship 63: 2 h, 34 commits over two days
    assert_quiet status(W::CommitCadence, days: { "2026-12-15" => 0.19, "2026-12-16" => 1.89 }, commits: spread(15, 0, 24, 19) + spread(16, 8, 21, 15))
    # ship 90 (approved, a stale screenshot only): 3 h over four days, 51 commits
    assert_quiet status(W::CommitCadence, days: { "2026-12-14" => 1.08, "2026-12-16" => 0.05, "2026-12-17" => 1.86, "2026-12-18" => 0.19 }, commits: spread(15, 0, 24, 20) + spread(17, 0, 24, 15) + spread(18, 6, 23.5, 16))
    # ship 6: 3.8 h over six days, 6 commits on two of them
    assert_quiet status(W::CommitCadence, days: { "2026-12-03" => 0.08, "2026-12-04" => 2.12, "2026-12-05" => 0.07, "2026-12-06" => 0.47, "2026-12-07" => 0.35, "2026-12-08" => 0.7 },
                        commits: [ at(6, 4), at(6, 8), at(6, 12), at(8, 3), at(8, 9), at(8, 14) ])
  end

  test "commit cadence does not judge under an hour and a half of coding, and cannot judge without commits to read" do
    assert_quiet status(W::CommitCadence, days: { "2026-12-10" => 0.64 }, commits: spread(10, 9, 9.1, 5))
    source = context.source
    source.commits = nil
    assert_predicate W::CommitCadence.call(context.with(source: source)), :unchecked?
  end

  # ---- AI share -------------------------------------------------------------------------------------------------------------------------------

  test "ai share warns from Hackatime's figure for the ships rejected for AI that Hackatime saw (70, 101, 114)" do
    assert_warns status(W::AiShare, coded_seconds: 13_790, ai_seconds: 8_876, days: { "2026-12-17" => 3.83 }), "hackatime"
    assert_warns status(W::AiShare, coded_seconds: 36_140, ai_seconds: 33_092, days: { "2026-12-12" => 10.04 }), "hackatime"
    assert_warns status(W::AiShare, coded_seconds: 20_611, ai_seconds: 13_121, days: { "2026-12-15" => 5.73 }), "hackatime"
  end

  test "ai share stays quiet for the approved ships with some AI (85: 25%, 113: 23%) and warns from 30%" do
    assert_quiet status(W::AiShare, coded_seconds: 20_241, ai_seconds: 4_970, days: { "2026-12-17" => 5.62 })
    assert_quiet status(W::AiShare, coded_seconds: 2_455, ai_seconds: 557, days: { "2026-12-19" => 0.68 })
    assert_quiet status(W::AiShare, coded_seconds: 10_000, ai_seconds: 2_900, days: { "2026-12-19" => 2.78 })
    assert_warns status(W::AiShare, coded_seconds: 10_000, ai_seconds: 3_000, days: { "2026-12-19" => 2.78 }), "hackatime"
  end

  test "ai share reads commit messages: ship 94's commits were marked as generated by an AI tool; one such commit among many is not enough" do
    tagged = [ "Generated by Windsurf", "feat: page\n\nGenerated by Windsurf", "fix\n\nGenerated with Claude Code" ].map { |message| { sha: "a", at: at(18, 10), message: message } }
    assert_warns status(W::AiShare, ai_seconds: 0, days: { "2026-12-18" => 2.23 }, commits: tagged + [ { sha: "b", at: at(18, 11), message: "readme" } ]), "commit_messages"
    one = [ { sha: "a", at: at(18, 10), message: "Co-authored-by: Copilot <x>" } ] + Array.new(9) { |i| { sha: i.to_s, at: at(18, 11 + i / 10.0), message: "work" } }
    assert_quiet status(W::AiShare, ai_seconds: 0, days: { "2026-12-18" => 2.23 }, commits: one)
  end

  test "ai share is not a pass when Hackatime could not say (a draft it has not read yet): unchecked, though the commits can be read" do
    assert_predicate status(W::AiShare, ai_seconds: nil, commits: spread(10, 8, 12, 6)), :unchecked?
  end

  test "ai share is unchecked when neither Hackatime nor the commits can say" do
    ctx = context(ai_seconds: nil)
    ctx.source.commits = nil
    assert_predicate W::AiShare.call(ctx), :unchecked?
  end

  # ---- README ---------------------------------------------------------------------------------------------------------------------------------

  test "readme content warns for a README that says almost nothing (ships 12, 97, 109)" do
    assert_warns status(W::ReadmeContent, readme: "# Snow\n\nA snow game.\n")
    assert_warns status(W::ReadmeContent, readme: "# Jump\n\nOpen index.html to play the game.\n")
    # ship 109: a title, a TestFlight link and build commands only
    assert_warns status(W::ReadmeContent, readme: "# Reader\n\n[Try it on TestFlight](https://testflight.apple.com/join/xxxx)\n\n```\nnpm install\nnpm run build\n```\n")
  end

  test "readme content stays quiet for the approved ships' READMEs (shortest: 17 and 22 words), and counts words, not code or links" do
    assert_quiet status(W::ReadmeContent, readme: "# Timer\n\nA small timer that lives in your menu bar and counts your breaks. Open it, press start, and it chimes when your hour is up.\n")
    assert_quiet status(W::ReadmeContent, readme: "# Site\n\nA personal site with a few pages about my projects, my school and what I am learning this year, built by hand with plain HTML.\n")
    assert_warns status(W::ReadmeContent, readme: ([ "word" ] * 15).join(" "))
    assert_quiet status(W::ReadmeContent, readme: ([ "word" ] * 16).join(" "))
    assert_warns status(W::ReadmeContent, readme: "# A\n\n" + "run this command now\n" * 3 + "```\n#{'code ' * 80}\n```\n![badge](x.png) https://example.com/a/very/long/link")
  end

  test "readme content is unchecked when there is no README (the form blocks that) or it cannot be read" do
    assert_predicate status(W::ReadmeContent, readme: :none), :unchecked?
    assert_predicate status(W::ReadmeContent, readme: nil), :unchecked?
  end

  # ---- playable link --------------------------------------------------------------------------------------------------------------------------

  test "playable not build warns for a link to the code, a missing release, or a release with no build (ships 48, 10, 93, 41, 8, 7)" do
    assert_warns status(W::PlayableNotBuild, demo_url: "https://github.com/someone/other-repo"), "code_page", key: :kind
    assert_warns status(W::PlayableNotBuild, demo_url: "https://github.com/o/r/tree/main/game"), "code_page", key: :kind
    assert_warns status(W::PlayableNotBuild, demo_url: "https://github.com/user-attachments/assets/00000000-0000-0000-0000-000000000000"), "code_page", key: :kind
    assert_warns status(W::PlayableNotBuild, demo_url: "https://github.com/o/r/releases/tag/v0.1.0-alpha.1"), "release_missing", key: :kind
    assert_warns status(W::PlayableNotBuild, demo_url: "https://github.com/o/r/releases/tag/v1.0", releases_by_tag: { "v1.0" => release([ "main.py", 6_000 ]) }), "release_no_build", key: :kind
    assert_warns status(W::PlayableNotBuild, demo_url: "https://github.com/o/r/releases/tag/v1.0", releases_by_tag: { "v1.0" => release }), "release_no_build", key: :kind
    assert_warns status(W::PlayableNotBuild, demo_url: "https://github.com/o/r/releases/tag/v1.0", releases_by_tag: { "v1.0" => release([ "run.sh", 900 ], [ "game-source.zip", 80_000 ]) }), "release_no_build", key: :kind
    assert_warns status(W::PlayableNotBuild, demo_url: "https://codespaces.new/o/r/"), "code_editor", key: :kind
  end

  test "playable not build passes releases with a build (ships 13, 33, 46, 57, 67, 114, 99)" do
    sept = release([ "tool-linux-x86_64", 4_000_000 ], [ "tool-windows-x86_64.exe", 4_100_000 ])
    assert_quiet status(W::PlayableNotBuild, demo_url: "https://github.com/o/r/releases/tag/v0.1.0", releases_by_tag: { "v0.1.0" => sept })
    assert_quiet status(W::PlayableNotBuild, demo_url: "https://github.com/O/R/releases/latest", latest: release([ "game.exe", 9_000_000 ]))
    assert_quiet status(W::PlayableNotBuild, demo_url: "https://github.com/o/r/releases", release_list: [ release([ "App-v0.2.0-windows-x64-setup.exe" ], [ "App-v0.2.0-windows-x64.zip" ], [ "SHA256SUMS.txt", 200 ]) ])
    assert_quiet status(W::PlayableNotBuild, demo_url: "https://github.com/o/r/releases/tag/4.7.5", releases_by_tag: { "4.7.5" => release([ "Game-4.7.5.apk" ], [ "Notes-4.7.5.txt", 100 ]) })
  end

  test "playable not build never flags a link on another host: itch.io, GitHub Pages, Vercel, Netlify, a download page, a store, a mod page, a chat message" do
    [ "https://someone.itch.io/game", "https://someone.github.io/game/", "https://thing.vercel.app/", "https://thing.netlify.app/", "https://thing.surge.sh",
      "https://modrinth.com/mod/thing", "https://testflight.apple.com/join/abc", "https://example.slack.com/archives/C0000000000", "https://example.com/downloads/game.zip",
      "https://www.example.com", "https://cupid.hackclub.com/play/abc123" ].each do |link|
      assert_quiet status(W::PlayableNotBuild, demo_url: link)
    end
  end

  test "playable not build is unchecked while there is no link, or GitHub cannot say" do
    assert_predicate status(W::PlayableNotBuild, demo_url: nil), :unchecked?
    assert_predicate status(W::PlayableNotBuild, demo_url: "https://github.com/o/r/releases/tag/v1", releases_by_tag: { "v1" => nil }), :unchecked?
  end

  # ---- repository files -----------------------------------------------------------------------------------------------------------------------

  test "repo files warns for a repository with only notes or a zip (ships 24, 43, 55, 81) and a Godot project without project.godot (106)" do
    assert_warns status(W::RepoNoProjectFiles, tree: tree("README.md", "JOURNAL.md")), "no_source", key: :kind
    assert_warns status(W::RepoNoProjectFiles, tree: tree("README.md", "project_export.zip")), "archive_only", key: :kind
    assert_warns status(W::RepoNoProjectFiles, tree: tree("README.md", "project.zip", "LICENSE")), "archive_only", key: :kind
    assert_warns status(W::RepoNoProjectFiles, tree: tree("Main.tscn", "player.gd", "icon.svg", "export_presets.cfg", "README.md")), "godot_project_missing", key: :kind
    assert_warns status(W::RepoNoProjectFiles, tree: tree), "no_source", key: :kind # a repository with no commits yet (ship 48's)
  end

  test "repo files stays quiet for repositories that hold their project (approved ships, including a game-maker export that is all json and text)" do
    assert_quiet status(W::RepoNoProjectFiles, tree: tree("README.md", "main.py", "requirements.txt"))
    assert_quiet status(W::RepoNoProjectFiles, tree: tree("README.md", "index.html", "style.css", "app.js", "shot.png"))
    assert_quiet status(W::RepoNoProjectFiles, tree: tree("README.md", "game.json", "project.json", "rooms/rm1.json", "scripts/Player.txt", "assets/a1.json"))
    assert_quiet status(W::RepoNoProjectFiles, tree: tree("project.godot", "Scenes/Main.tscn", "Scripts/player.gd", "addons/terrain_3d/plugin.cfg"))
    assert_quiet status(W::RepoNoProjectFiles, tree: tree("README.md", "Cargo.toml", "src/main.rs"))
  end

  test "repo files does not judge a file list GitHub cut short, or one it would not give" do
    assert_predicate status(W::RepoNoProjectFiles, tree: tree("README.md", truncated: true)), :unchecked?
    assert_predicate status(W::RepoNoProjectFiles, tree: nil), :unchecked?
  end

  # ---- double dipping -------------------------------------------------------------------------------------------------------------------------

  def claim(programs, possible: true)
    UnifiedYsws::DoubleClaim::Claim.new(record_id: "rec1", programs: programs, approved_at: "2026-12-14", created_at: nil, hours: 5.3, kinds: [ "playable_url" ], ties: [ "same playable link" ],
                                        phrases: [ "the same playable link" ], possible: possible, same_person: true)
  end

  def verdict(*claims) = UnifiedYsws::DoubleClaim::Verdict.new(status: :checked, claims: claims, recent: 0, reason: nil)

  test "double dip warns for a record from another program in the Unified DB (ships 2, 32/45, 91) and for a game Cupid lists (80, 111)" do
    [ "Bashed", "Tickets", "Scraps v2" ].each do |program|
      result = W::DoubleDip.call(context(double_claim: -> { verdict(claim([ program ])) }))
      assert_warns result
      assert_equal [ program ], result.facts[:programs]
    end
    cupid = { "game" => { "listed" => true, "ships" => 0, "approvedHours" => 0 } }
    result = W::DoubleDip.call(context(double_claim: -> { verdict }, cupid: -> { cupid }))
    assert_warns result
    assert_includes result.facts[:programs], "Cupid"
    assert_warns W::DoubleDip.call(context(double_claim: -> { UnifiedYsws::DoubleClaim::Verdict.unchecked("no_token") }, cupid: -> { { "game" => { "approvedHours" => 2.5 } } }))
  end

  test "double dip stays quiet for a ship nothing else claims, an earlier record that cannot hold its time, and a Cupid game never shipped there" do
    assert_quiet W::DoubleDip.call(context(double_claim: -> { verdict }))
    assert_quiet W::DoubleDip.call(context(double_claim: -> { verdict(claim([ "Terra" ], possible: false)) }))
    assert_quiet W::DoubleDip.call(context(double_claim: -> { verdict }, cupid: -> { { "game" => { "listed" => false, "ships" => 0, "approvedHours" => 0 } } }))
  end

  test "double dip is unchecked when no lookup could run, and never raises" do
    assert_predicate W::DoubleDip.call(context(double_claim: -> { UnifiedYsws::DoubleClaim::Verdict.unchecked("check_failed") })), :unchecked?
    assert_predicate W::DoubleDip.call(context(double_claim: -> { raise "boom" }, cupid: -> { raise "boom" })), :unchecked?
  end

  test "Cupid finds the game id in a play link and asks about no other link" do
    assert_equal "abcdefghij", W::Cupid.game_id("https://cupid.hackclub.com/play/abcdefghij")
    assert_nil W::Cupid.game_id("https://someone.itch.io/game", "https://github.com/o/cupid-thing")
    assert_nil W::Cupid.lookup("https://someone.itch.io/game", fetch: ->(_id) { flunk "asked Cupid" })
    assert_equal({ "game" => {} }, W::Cupid.lookup("https://cupid.hackclub.com/play/abc", fetch: ->(id) { { "game" => {} } if id == "abc" }))
  end

  # ---- the whole set --------------------------------------------------------------------------------------------------------------------------

  test "ship 90 (approved; only a stale screenshot) is flagged by nothing" do
    ctx = context(days: { "2026-12-14" => 1.08, "2026-12-16" => 0.05, "2026-12-17" => 1.86, "2026-12-18" => 0.19 }, demo_url: "https://someone.github.io/site/", readme: "word " * 119,
                  commits: spread(15, 0, 24, 20) + spread(17, 0, 24, 15) + spread(18, 6, 23.5, 16), tree: tree("README.md", "index.html", "style.css", "script.js"),
                  double_claim: -> { verdict })
    results = W.call(ctx)
    assert_equal W.keys, results.map(&:key)
    assert_empty results.select(&:warn?).map(&:key)
  end

  test "every detector's answer is a key, a status and facts any screen can read, as JSON too" do
    result = W.call(context(commits: spread(10, 8, 12, 6), demo_url: "https://someone.itch.io/g", tree: tree("a.py"))).first
    assert_equal "commit_cadence", result.key
    assert_includes %i[ok warn unchecked], result.status
    assert_kind_of Hash, result.facts
    assert_equal %w[facts key status], result.as_json.stringify_keys.keys.sort
  end

  test "a detector that blows up is unchecked, not an error, and the others still answer" do
    ctx = context
    ctx.source.commits = Object.new # not an Array: CommitCadence and AiShare cannot read it
    results = W.call(ctx).index_by(&:key)
    assert_predicate results["commit_cadence"], :unchecked?
    assert_equal W.keys.size, results.size
  end

  test "only: runs just the detectors named" do
    assert_equal %w[readme_content], W.call(context, only: "readme_content").map(&:key)
  end
end
