require "json"
require "base64"

module Ships
  module Warnings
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
