require "net/http"
require "json"

module Ships
  # What the review page's timeline shows and its "is the repo public?" check answers: the repository's visibility and its commits inside the ship's
  # window (GitHub's public API, no token unless GITHUB_TOKEN is set: 60 requests an hour per server otherwise), and, when Hackatime can say, the
  # coded time between commits (the player's heartbeat spans, the same `read` scope the hours use). Cached for ten minutes per ship. Never raises: an
  # answer GitHub or Hackatime would not give is `repo: "unknown"` / no spans, and the page then asks the reviewer instead of answering for them.
  #
  #   repo      "public", "private" (GitHub says no such repository to the public, so private or gone) or "unknown"
  #   commits   [{ sha, message (first line, 120 chars), at (epoch seconds), seconds (coded time since the previous commit, or nil without spans) }]
  #   spans     [[start, end]] epoch seconds of coded time inside the window, or nil when Hackatime cannot say
  #   from, to  the window as epoch seconds (the player's own days)
  module RepoActivity
    API = "https://api.github.com".freeze
    TTL = 10.minutes
    MAX_COMMITS = 100
    # Lines added and removed need one GitHub request per commit (the list does not carry them), so only the newest few are fetched without a token:
    # 60 requests an hour per server is all GitHub gives. The rest show no line counts.
    MAX_STATS = 12
    MAX_STATS_WITH_TOKEN = 60

    module_function

    def call(ship, http: method(:fetch), spans_source: -> { spans(ship) })
      Rails.cache.fetch("ship-repo-activity/#{ship.id}/#{ship.updated_at.to_i}", expires_in: TTL) { build(ship, http, spans_source) }
    end

    def build(ship, http, spans_source)
      zone = ActiveSupport::TimeZone[ship.user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]
      from = zone.local(ship.window_start_date.year, ship.window_start_date.month, ship.window_start_date.day).beginning_of_day
      to = zone.local(ship.window_end_date.year, ship.window_end_date.month, ship.window_end_date.day).end_of_day
      spans = safely { spans_source.call }
      commits = []
      repo = "unknown"
      match = Projects::RepoUrl::PATTERN.match(Projects::RepoUrl.normalize(ship.repo_url).to_s)
      if match
        path = "/repos/#{match[:owner]}/#{match[:repo]}"
        repo_response = http.call(path)
        repo = visibility(repo_response)
        info = repo_info(repo_response) if repo == "public"
        readme = readme_size(http.call("#{path}/readme")) if repo == "public"
        commits = commit_list(http.call("#{path}/commits?per_page=#{MAX_COMMITS}&since=#{from.utc.iso8601}&until=#{to.utc.iso8601}")) if repo == "public"
      end
      commits = with_stats(commits, http, path) if repo == "public"
      attributed = attribute(commits, spans, from.to_f)
      { repo: repo, info: info || {}, readme: readme, commits: attributed, spans: spans, from: from.to_f, to: to.to_f,
        uncommitted: spans && overlap(spans, (commits.last&.dig(:at) || from.to_f), to.to_f).round }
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

    def commit_list(response)
      code, body = response
      return [] unless code == 200

      Array(JSON.parse(body.to_s)).filter_map do |row|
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

    # [status code, body] from GitHub, or [nil, nil] on any network problem or when GitHub says the allowance is used up (the answer is then "unchecked" /
    # "unknown", the same as a timeout, and nothing waits on it). Every GitHub request in the app goes through here, so the token (GITHUB_TOKEN, when set)
    # is sent on all of them.
    def fetch(path)
      uri = URI("#{API}#{path}")
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5) { |connection| connection.request(github_request(uri)) }
      return [ nil, nil ] if rate_limited?(response)

      [ response.code.to_i, response.body ]
    rescue StandardError
      [ nil, nil ]
    end

    def github_request(uri)
      request = Net::HTTP::Get.new(uri)
      request["Accept"] = "application/vnd.github+json"
      request["User-Agent"] = "battletown-review"
      request["Authorization"] = "Bearer #{ENV['GITHUB_TOKEN']}" if ENV["GITHUB_TOKEN"].present?
      request
    end

    # 429, or 403 with no requests left (GitHub's primary limit) or a Retry-After (its secondary limit).
    def rate_limited?(response)
      code = response.code.to_i
      code == 429 || (code == 403 && (response["x-ratelimit-remaining"].to_s.strip == "0" || response["retry-after"].present?))
    end
  end
end
