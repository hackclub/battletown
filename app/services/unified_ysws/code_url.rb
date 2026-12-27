module UnifiedYsws
  # One spelling of a code URL, so "https://www.GitHub.com/A/B.git/tree/main" and "github.com/a/b" are the same project, as Save Point compares
  # them (Ship::EarlierShip.normalize in hackclub/savepoint). The key is what the read-only lookup searches the Unified table for, and what a row
  # it finds must match exactly to count as the same code.
  module CodeUrl
    # Only GitHub's repository is the first two path segments ("/tree/main" and the like follow it). Anywhere else the repository can sit deeper (GitLab
    # subgroups, sourcehut's "~user/repo"), so the whole path is the key and two different repos never collapse into one.
    TRIMMED_HOSTS = %w[github.com].freeze

    module_function

    # The normalised URL, or nil when it is too short to search for (or would not be safe inside a filter formula: Airtable::Client::CODE_KEY).
    def key(url)
      value = plain(url)
      host, owner, repo = value.split("/")
      value = value.sub(%r{/-/.*\z}, "").delete_suffix(".git") # GitLab's "/-/tree/main" pages are not part of the repository's address
      value = [ host, owner, repo.to_s.delete_suffix(".git") ].compact_blank.join("/") if TRIMMED_HOSTS.include?(host) && repo.present?
      value if value.match?(Airtable::Client::CODE_KEY)
    end

    # A playable link's key: lowercase, no scheme, no "www.", no query or fragment, no trailing slash. Nothing else is trimmed (a demo page's path is
    # part of what it is), so two links match only when these are equal. Nil when it would not be safe inside a filter formula.
    def playable_key(url)
      value = plain(url)
      value if value.match?(Airtable::Client::PLAYABLE_KEY)
    end

    def plain(url) = url.to_s.strip.downcase.sub(%r{\A[a-z][a-z0-9+.-]*://}, "").sub(/\Awww\./, "").sub(/[?#].*\z/, "").sub(%r{/+\z}, "")
    private_class_method :plain
  end
end
