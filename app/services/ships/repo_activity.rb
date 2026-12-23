require "json"

module Ships
  # What the review page's timeline shows and its "is the repo public?" check answers: the repository's visibility and its commits inside the ship's
  # window (GitHub's public API, no token unless GITHUB_TOKEN is set: 60 requests an hour per server otherwise), and, when Hackatime can say, the
  # coded time between commits (the player's heartbeat spans, the same `read` scope the hours use). Cached for ten minutes per ship. Never raises: an
  # answer GitHub or Hackatime would not give is `repo: "unknown"` / no spans, and the page then asks the reviewer instead of answering for them.
  #
  #   repo      "public", "private" (GitHub says no such repository to the public, so private or gone), "unknown" or "other" (the link is to another git host:
  #             GitHub is never asked, the reviewer looks at the code themselves)
  #   commits   [{ sha, message (first line, 120 chars), at (epoch seconds), seconds (coded time since the previous commit, or nil without spans) }]
  #             For "other", and for a player who chose "I don't use GitHub" (even when the link is on github.com), the commits are the player's own "I've committed"
  #             presses (CommitSkip, kind "committed") for this project inside the window, the same shape as a GitHub commit (no sha), so everything that reads
  #             commits treats them alike; `source: "self_reported"` on the result is the only marker.
  #             Only the player's own commits count (GitHub's `author=<login>` from their GithubConnection, rows re-checked), so a repository shared with
  #             others shows only theirs. A player with no GitHub connection cannot be picked out: every commit is kept and `all_authors: true` says so.
  #             A connected player whose own list is empty while the repository does have commits in the window (their pushes carry an email that is not linked to their
  #             GitHub account, so GitHub gives them no author) gets `others_commits: true`, so the timeline can say why it is empty.
  #   force_pushes  [{ at (epoch seconds), restored (how many commits only the pre-push history still holds) }]: force pushes of the default branch since the window
  #             began. A player who resets git leaves their earlier commits off the branch, so the commit list also reads each pushed-over tip (GitHub's repository
  #             activity API names it: `before`), up to MAX_FORCE_PUSHES, and merges what it finds in, de-duplicated by SHA. Empty when there was none or GitHub would not say.
  #   spans     [[start, end]] epoch seconds of coded time inside the window, or nil when Hackatime cannot say
  #   from, to  the window as epoch seconds (the player's own days)
  module RepoActivity
    TTL = 10.minutes
    MAX_COMMITS = 100
    # Lines added and removed need one GitHub request per commit (the list does not carry them), so only the newest few are fetched without a token:
    # 60 requests an hour per server is all GitHub gives. The rest show no line counts.
    MAX_FORCE_PUSHES = 5
    MAX_STATS = 12
    MAX_STATS_WITH_TOKEN = 60

    module_function

    def call(ship, http: method(:fetch), spans_source: -> { spans(ship) })
      Rails.cache.fetch("ship-repo-activity/v2/#{ship.id}/#{ship.updated_at.to_i}/#{ship.user.github_connection&.login}/#{ship.user.github_opted_out?}", expires_in: TTL) { build(ship, http, spans_source) }
    end

    def build(ship, http, spans_source)
      zone = ActiveSupport::TimeZone[ship.user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]
      from = zone.local(ship.window_start_date.year, ship.window_start_date.month, ship.window_start_date.day).beginning_of_day
      to = zone.local(ship.window_end_date.year, ship.window_end_date.month, ship.window_end_date.day).end_of_day
      spans = safely { spans_source.call }
      commits = []
      repo = "unknown"
      login = ship.user.github_connection&.login.presence
      match = Projects::RepoUrl::PATTERN.match(Projects::RepoUrl.normalize(ship.repo_url).to_s)
      repo = "other" if !match && Projects::RepoUrl.normalize(ship.repo_url)
      # A player who chose "I don't use GitHub" says "I've committed" instead, whichever host their link is on: their presses are their commits, so a github.com link
      # does not draw every author's commits as if they were theirs. The repository itself (visibility, fork, README) is still read from GitHub.
      self_reporting = repo == "other" || ship.user.github_opted_out?
      others_commits = false
      force_pushes = []
      if match
        path = "/repos/#{match[:owner]}/#{match[:repo]}"
        repo_response = http.call(path)
        repo = visibility(repo_response)
        info = repo_info(repo_response) if repo == "public"
        readme = readme_size(http.call("#{path}/readme")) if repo == "public"
        if repo == "public" && !self_reporting
          query = { per_page: MAX_COMMITS, since: from.utc.iso8601, until: to.utc.iso8601, author: login }.compact.to_query
          commits = commit_list(http.call("#{path}/commits?#{query}"), login)
          commits, force_pushes = with_force_pushed_history(commits, http, path, repo_response, from, to, login)
          others_commits = login.present? && commits.empty? && commit_list(http.call("#{path}/commits?#{{ per_page: 1, since: from.utc.iso8601, until: to.utc.iso8601 }.to_query}")).any?
        end
      end
      commits = with_stats(commits, http, path) if repo == "public" && !self_reporting
      commits = self_reported(ship, from, to) if self_reporting
      attributed = attribute(commits, spans, from.to_f)
      { repo: repo, source: (self_reporting ? "self_reported" : "github"), info: info || {}, readme: readme, all_authors: (repo == "public" && !self_reporting && login.nil?), others_commits: others_commits, force_pushes: force_pushes,
        commits: attributed, spans: spans, from: from.to_f, to: to.to_f,
        uncommitted: spans && overlap(spans, (commits.last&.dig(:at) || from.to_f), to.to_f).round }
    end

    # A force push of the default branch drops the commits it overwrote from the branch's history, so the commit list would start after nearly all the hours. GitHub keeps
    # them reachable from the old tip (`before` in the repository activity), so read the window's commits from each such tip too and merge them in. Fails soft: any
    # answer GitHub will not give leaves the list as it was. Returns [commits, [{ at, restored }]].
    def with_force_pushed_history(commits, http, path, repo_response, from, to, login)
      branch = JSON.parse(repo_response.last.to_s)["default_branch"].to_s
      return [ commits, [] ] if branch.blank?

      code, body = http.call("#{path}/activity?#{{ activity_type: "force_push", ref: "refs/heads/#{branch}", per_page: 30 }.to_query}")
      rows = code == 200 ? JSON.parse(body.to_s) : []
      pushes = Array(rows).select { |row| row.is_a?(Hash) && row["before"].present? && Time.zone.parse(row["timestamp"].to_s)&.>=(from) }.first(MAX_FORCE_PUSHES)
      known = commits.to_h { |commit| [ commit[:sha], commit ] }
      found = pushes.filter_map do |row|
        query = { per_page: MAX_COMMITS, sha: row["before"], since: from.utc.iso8601, until: to.utc.iso8601, author: login }.compact.to_query
        earlier = commit_list(http.call("#{path}/commits?#{query}"), login).reject { |commit| known.key?(commit[:sha]) }
        earlier.each { |commit| known[commit[:sha]] = commit }
        { at: Time.zone.parse(row["timestamp"]).to_f, restored: earlier.size } if earlier.any?
      end
      [ known.values.sort_by { |commit| commit[:at] }.last(MAX_COMMITS), found.sort_by { |push| push[:at] } ]
    rescue StandardError
      [ commits, [] ]
    end

    # A non-GitHub link has no commits to read, so the player's "I've committed" presses in the window stand in for them, oldest first. Old "skip" rows are not
    # commits and are left out.
    def self_reported(ship, from, to)
      CommitSkip.where(user_id: ship.user_id, project_id: ship.project_id, kind: "committed", created_at: from..to).order(:created_at).map do |press|
        { sha: nil, short: nil, message: "Marked as committed", body: nil, at: press.created_at.to_f }
      end
    end

    def visibility(response)
      code, body = response
      return "unknown" unless code
      return "private" if code == 404
      return "unknown" unless code == 200

      JSON.parse(body.to_s)["private"] == false ? "public" : "private"
    rescue JSON::ParserError
      "unknown"
    end

    # What GitHub says about the repository itself: a fork (of what), a template, or made from one, and when it was created.
    def repo_info(response)
      body = JSON.parse(response.last.to_s)
      { fork: body["fork"] == true, parent: body.dig("parent", "full_name"), template: body["is_template"] == true, from_template: body.dig("template_repository", "full_name"),
        created_at: body["created_at"] }
    rescue JSON::ParserError
      {}
    end

    # The README's size in bytes, 0 when the repository has none, nil when GitHub would not say.
    def readme_size(response)
      code, body = response
      return 0 if code == 404
      return nil unless code == 200

      JSON.parse(body.to_s)["size"]
    rescue JSON::ParserError
      nil
    end

    def commit_list(response, login = nil)
      code, body = response
      return [] unless code == 200

      Array(JSON.parse(body.to_s)).filter_map do |row|
        next if login && !row.dig("author", "login").to_s.casecmp?(login)

        at = Time.zone.parse(row.dig("commit", "committer", "date").to_s)&.to_f
        full = row.dig("commit", "message").to_s
        { sha: row["sha"].to_s, short: row["sha"].to_s.first(7), message: full.lines.first.to_s.strip.first(120), body: full.lines.drop(1).join.strip.first(300), at: at } if at
      end.sort_by { |commit| commit[:at] }
    rescue JSON::ParserError
      []
    end

    # Adds `additions` / `deletions` to the newest commits (see MAX_STATS); a commit GitHub would not give stats for keeps none.
    def with_stats(commits, http, path)
      limit = ENV["GITHUB_TOKEN"].present? ? MAX_STATS_WITH_TOKEN : MAX_STATS
      newest = commits.last(limit).map { |commit| commit[:sha] }
      commits.map do |commit|
        next commit unless newest.include?(commit[:sha])

        code, body = http.call("#{path}/commits/#{commit[:sha]}")
        stats = code == 200 ? (JSON.parse(body.to_s)["stats"] rescue nil) : nil
        stats ? commit.merge(additions: stats["additions"], deletions: stats["deletions"]) : commit
      end
    end

    # Each commit gets the coded time between the commit before it (the window's start for the first) and itself.
    def attribute(commits, spans, from)
      previous = from
      commits.map do |commit|
        seconds = spans && overlap(spans, previous, commit[:at]).round
        previous = commit[:at]
        commit.merge(seconds: seconds)
      end
    end

    def overlap(spans, from, to) = spans.sum { |starts, ends| [ [ ends, to ].min - [ starts, from ].max, 0 ].max }

    # The player's heartbeat spans for the ship's Hackatime projects inside its window, or nil when the live source is off or says nothing.
    def spans(ship)
      return demo_spans(ship) if Rails.env.development? && ENV["DEMO_SPANS"].present?
      return unless Hackatime.source_name == "http"

      source = Hackatime.source
      zone = ActiveSupport::TimeZone[ship.user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]
      source.spans(user: ship.user, from: ship.window_start_date.in_time_zone(zone).beginning_of_day, to: ship.window_end_date.in_time_zone(zone).end_of_day,
                   projects: Array(ship.hackatime_projects).compact_blank)
    end

    # Development only (DEMO_SPANS=1): invented coding time, a long morning and a long afternoon stretch of varying length on each day of the window, so the
    # review page's timeline can be tried without a Hackatime account.
    def demo_spans(ship)
      zone = ActiveSupport::TimeZone[ship.user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]
      (ship.window_start_date..ship.window_end_date).flat_map.with_index do |date, i|
        day = zone.local(date.year, date.month, date.day)
        [ [ day + 8.hours, day + 8.hours + (180 + (i * 37) % 180).minutes ], [ day + 13.hours, day + 13.hours + (240 + (i * 53) % 180).minutes ] ].map { |a, b| [ a.to_f, b.to_f ] }
      end
    end

    def safely
      yield
    rescue StandardError
      nil
    end

    # [status code, body] from GitHub, or [nil, nil] on any network problem (Github::Api, shared with the dashboard's commit mark).
    def fetch(path, accept: "application/vnd.github+json") = Github::Api.get(path, accept: accept)
  end
end
