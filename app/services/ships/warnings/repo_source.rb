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
  end
end
