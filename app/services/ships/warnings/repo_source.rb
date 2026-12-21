require "json"
require "base64"

module Ships
  module Warnings
    # Questions about a repository as it was at a moment (`as_of`): commits in the window, the README and file list at the newest commit then, and (GitHub only)
    # releases published by then. Every answer is nil when the host would not say (rate limit, timeout, odd answer), :none when it said there is nothing
    # (no README, no such release), so a detector can tell "could not look" from "looked and found nothing".
    #
    # RepoSource.for picks the source for a link: GitHub through Github::Api (the one place that talks to GitHub, token and all), Codeberg through its public
    # Gitea API, anything else a NullSource that answers nil to everything (the reviewer opens that link themselves).
    module RepoSource
      module_function

      def for(url, window_from:, as_of:, http: Github::Api.method(:get), gitea_http: nil)
        text = url.to_s.strip
        if (match = Projects::RepoUrl::PATTERN.match(Projects::RepoUrl.normalize(text).to_s)) && Projects::RepoUrl.github?(Projects::RepoUrl.normalize(text))
          GithubSource.new(owner: match[:owner], name: match[:repo], window_from: window_from, as_of: as_of, http: http)
        elsif (match = %r{\Ahttps://(?:www\.)?codeberg\.org/(?<owner>[^/\s]+)/(?<repo>[^/\s?#]+)}i.match(text))
          GiteaSource.new(owner: match[:owner], name: match[:repo].delete_suffix(".git"), window_from: window_from, as_of: as_of, http: gitea_http)
        else
          NullSource.new
        end
      end
    end

    class NullSource
      def host = nil
      def repo_state = nil
      def commits = nil
      def readme = nil
      def tree = nil
      def release_by_tag(_tag) = nil
      def latest_release = nil
      def releases = nil
    end

    # Shared bookkeeping: memoizes each answer once.
    class BaseSource
      attr_reader :owner, :name

      def initialize(owner:, name:, window_from:, as_of:)
        @owner = owner
        @name = name
        @window_from = window_from
        @as_of = as_of
        @memo = {}
      end

      def memo(key) = @memo.key?(key) ? @memo[key] : (@memo[key] = yield)

      def parse(body)
        JSON.parse(body.to_s)
      rescue JSON::ParserError
        nil
      end
    end

    class GithubSource < BaseSource
      MAX_PAGES = 3

      def initialize(http: Github::Api.method(:get), **options)
        super(**options)
        @http = http
      end

      def host = "github"
      def path = "/repos/#{owner}/#{name}"

      # "public", "missing" (GitHub says no such repository: private or gone) or nil.
      def repo_state
        memo(:repo) do
          code, body = @http.call(path)
          if code == 404 then "missing"
          elsif code == 200 then JSON.parse(body.to_s)["private"] == false ? "public" : "missing"
          end
        rescue JSON::ParserError
          nil
        end
      end

      # [{sha, at (Time), message (the whole message)}] made in the window, oldest first. nil when GitHub would not say. Every author (a team repository shows all).
      def commits
        memo(:commits) { fetch_commits }
      end

      # The newest commit at or before `as_of` (any time, any author): the repository as the ship was sent.
      def head_sha
        memo(:head) do
          code, body = @http.call("#{path}/commits?#{{ per_page: 1, until: @as_of.utc.iso8601 }.to_query}")
          code == 200 ? Array(JSON.parse(body.to_s)).first&.dig("sha") : nil
        rescue JSON::ParserError
          nil
        end
      end

      # The README's text at head_sha: a String, :none when there is none, nil when unknown.
      def readme
        memo(:readme) do
          sha = head_sha
          next nil unless sha
          code, body = @http.call("#{path}/readme?ref=#{sha}")
          if code == 404 then :none
          elsif code == 200
            data = JSON.parse(body.to_s)
            data["encoding"] == "base64" ? Base64.decode64(data["content"].to_s).force_encoding("UTF-8").scrub : data["content"].to_s
          end
        rescue JSON::ParserError
          nil
        end
      end

      # { paths: [file paths], truncated: bool } at head_sha, nil when unknown.
      def tree
        memo(:tree) do
          sha = head_sha
          next nil unless sha
          code, body = @http.call("#{path}/git/trees/#{sha}?recursive=1")
          next nil unless code == 200
          data = JSON.parse(body.to_s)
          { paths: Array(data["tree"]).select { |row| row["type"] == "blob" }.map { |row| row["path"] }, truncated: data["truncated"] == true }
        rescue JSON::ParserError
          nil
        end
      end

      # A release as { tag, name, published_at, assets: [{ name, size }] } (only assets there by `as_of`), :none when GitHub has no such release, nil when unknown.
      def release_by_tag(tag)
        memo([ :tag, tag ]) { release_from(*@http.call("#{path}/releases/tags/#{ERB::Util.url_encode(tag)}")) }
      end

      def latest_release = memo(:latest) { release_from(*@http.call("#{path}/releases/latest")) }

      # Published releases by `as_of`, newest first; [] when none; nil when unknown.
      def releases
        memo(:releases) do
          code, body = @http.call("#{path}/releases?per_page=30")
          next nil unless code == 200
          Array(JSON.parse(body.to_s)).filter_map { |row| shape(row) }
        rescue JSON::ParserError
          nil
        end
      end

      private

      def fetch_commits
        all = []
        1.upto(MAX_PAGES) do |page|
          query = { per_page: 100, page: page, since: @window_from.utc.iso8601, until: @as_of.utc.iso8601 }.to_query
          code, body = @http.call("#{path}/commits?#{query}")
          return nil unless code == 200 || code == 409 # 409: an empty repository
          rows = code == 409 ? [] : Array(JSON.parse(body.to_s))
          all.concat(rows.filter_map do |row|
            at = Time.zone.parse(row.dig("commit", "committer", "date").to_s)
            { sha: row["sha"].to_s, at: at, message: row.dig("commit", "message").to_s } if at
          end)
          break if rows.size < 100
        end
        all.sort_by { |commit| commit[:at] }
      rescue JSON::ParserError
        nil
      end

      def release_from(code, body)
        return :none if code == 404
        return nil unless code == 200
        shape(JSON.parse(body.to_s)) || :none
      rescue JSON::ParserError
        nil
      end

      def shape(row)
        published = Time.zone.parse((row["published_at"] || row["created_at"]).to_s)
        return nil if row["draft"] || (published && published > @as_of + 1.minute)
        assets = Array(row["assets"]).filter_map do |asset|
          made = Time.zone.parse(asset["created_at"].to_s)
          { name: asset["name"].to_s, size: asset["size"].to_i } unless made && made > @as_of + 1.minute
        end
        { tag: row["tag_name"].to_s, name: row["name"].to_s, published_at: published, assets: assets }
      end
    end

    # Codeberg (Forgejo/Gitea): commits, README and files, public API, no token. Releases are not read there.
    class GiteaSource < BaseSource
      BASE = "https://codeberg.org/api/v1".freeze

      # `http`: ->(path) { [status, body] } against Codeberg's API (the live one by default; replaceable in tests and the backtest).
      def initialize(http: nil, **options)
        super(**options)
        @http = http || method(:fetch)
      end

      def host = "codeberg"
      def path = "/repos/#{owner}/#{name}"

      def get(rest) = @http.call(rest)

      def fetch(rest)
        uri = URI("#{BASE}#{rest}")
        request = Net::HTTP::Get.new(uri)
        request["User-Agent"] = "battletown-review"
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 8) { |connection| connection.request(request) }
        [ response.code.to_i, response.body ]
      rescue StandardError
        [ nil, nil ]
      end

      def repo_state
        memo(:repo) do
          code, body = get(path)
          if code == 404 then "missing"
          elsif code == 200 then parse(body)&.dig("private") == false ? "public" : "missing"
          end
        end
      end

      def commits
        memo(:commits) do
          code, body = get("#{path}/commits?#{{ limit: 50, stat: false, verification: false, files: false, since: @window_from.utc.iso8601, until: @as_of.utc.iso8601 }.to_query}")
          next nil unless code == 200
          rows = Array(parse(body))
          rows.filter_map do |row|
            at = Time.zone.parse(row.dig("commit", "committer", "date").to_s)
            { sha: row["sha"].to_s, at: at, message: row.dig("commit", "message").to_s } if at && at >= @window_from && at <= @as_of
          end.sort_by { |commit| commit[:at] }
        end
      end

      def head_sha
        memo(:head) do
          code, body = get("#{path}/commits?limit=50&stat=false&verification=false&files=false")
          next nil unless code == 200
          rows = Array(parse(body)).select { |row| (at = Time.zone.parse(row.dig("commit", "committer", "date").to_s)) && at <= @as_of }
          rows.first&.dig("sha")
        end
      end

      def readme
        memo(:readme) do
          sha = head_sha
          next nil unless sha
          code, body = get("#{path}/raw/README.md?ref=#{sha}")
          if code == 404 then :none
          elsif code == 200 then body.to_s.dup.force_encoding("UTF-8").scrub
          end
        end
      end

      def tree
        memo(:tree) do
          sha = head_sha
          next nil unless sha
          code, body = get("#{path}/git/trees/#{sha}?recursive=true&per_page=1000")
          next nil unless code == 200
          data = parse(body) || {}
          { paths: Array(data["tree"]).select { |row| row["type"] == "blob" }.map { |row| row["path"] }, truncated: data["truncated"] == true }
        end
      end

      def release_by_tag(_tag) = nil
      def latest_release = nil
      def releases = nil
    end
  end
end
