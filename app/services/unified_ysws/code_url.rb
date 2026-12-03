module UnifiedYsws
  # One spelling of a code URL, so "https://www.GitHub.com/A/B.git/tree/main" and "github.com/a/b" are the same project, as Save Point compares
  # them (Ship::EarlierShip.normalize in hackclub/savepoint). The key is what the read-only lookup searches the Unified table for, and what a row
  # it finds must match exactly to count as the same code.
  module CodeUrl
    REPO_HOSTS = %w[github.com gitlab.com codeberg.org bitbucket.org].freeze

    module_function

    # The normalised URL, or nil when it is too short to search for (or would not be safe inside a filter formula: Airtable::Client::CODE_KEY).
    def key(url)
      value = url.to_s.strip.downcase.sub(%r{\A[a-z][a-z0-9+.-]*://}, "").sub(/\Awww\./, "").sub(/[?#].*\z/, "").sub(%r{/+\z}, "")
      host, owner, repo = value.split("/")
      value = [ host, owner, repo.to_s.delete_suffix(".git") ].compact_blank.join("/") if REPO_HOSTS.include?(host) && repo.present?
      value if value.match?(Airtable::Client::CODE_KEY)
    end

    # The GitHub account in a ship's code URL ("https://github.com/someone/game" is "someone"), as Save Point fills "GitHub Username".
    def github_username(url) = url.to_s[%r{\Ahttps://github\.com/([A-Za-z0-9-]{1,39})/}, 1]
  end
end
