require "json"
require "base64"

module Ships
  module Warnings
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

      # The newest commit at or before `as_of` (any time, any author): the repository as the ship was sent. :none for a repository with no commits yet.
      def head_sha
        memo(:head) do
          code, body = @http.call("#{path}/commits?#{{ per_page: 1, until: @as_of.utc.iso8601 }.to_query}")
          if code == 409 then :none # an empty repository
          elsif code == 200 then Array(JSON.parse(body.to_s)).first&.dig("sha") || :none
          end
        rescue JSON::ParserError
          nil
        end
      end

      # The README's text at head_sha: a String, :none when there is none, nil when unknown.
      def readme
        memo(:readme) do
          sha = head_sha
          next nil unless sha
          next :none if sha == :none
          code, body = @http.call("#{path}/readme?ref=#{sha}")
          if code == 404 then :none
          elsif code == 200
            data = JSON.parse(body.to_s)
            @readme_html_url = data["html_url"]
            data["encoding"] == "base64" ? Base64.decode64(data["content"].to_s).force_encoding("UTF-8").scrub : data["content"].to_s
          end
        rescue JSON::ParserError
          nil
        end
      end

      # The README's page on GitHub as the README API reports it (its html_url), known once `readme` has read it; nil otherwise.
      def readme_html_url
        readme
        @readme_html_url
      end

      # { paths: [file paths], truncated: bool } at head_sha, nil when unknown.
      def tree
        memo(:tree) do
          sha = head_sha
          next nil unless sha
          next({ paths: [], truncated: false }) if sha == :none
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
  end
end
