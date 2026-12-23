module Projects
  # Code repository URLs in one canonical form, so two spellings of the same repo compare equal.
  #
  # GitHub: lowercase, https, no "www.", no ".git", no trailing slash, and only the plain https://github.com/<owner>/<repo> shape (deep links like
  # /tree/main, query strings and ssh remotes are nil). PATTERN is that shape alone: the services that call GitHub's API (Github::Commits,
  # Ships::RepoActivity) match it, so a link on any other host never reaches GitHub.
  #
  # Any other git host (GitLab and its subgroups, Codeberg, Bitbucket, sourcehut's ~user, a self-hosted one): https only, a plain DNS host name (no
  # port, no userinfo, no IP address), two to six path segments, no query and no fragment. The host is lowercased and ".git" and a trailing slash are
  # dropped; the path keeps its case, since most hosts are case sensitive. Nothing here asks the host whether the repository exists.
  module RepoUrl
    PATTERN = %r{\A(?:https?://)(?:www\.)?github\.com/(?<owner>[a-z0-9-]{1,39})/(?<repo>[a-z0-9._-]{1,100}?)(?:\.git)?/*\z}
    MAX_LENGTH = 300
    HOST = /\A(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9]\z/
    SEGMENT = /\A[A-Za-z0-9._~-]+\z/
    SEGMENTS = (2..6)

    # "HTTP://www.GitHub.com/Octo/Cat.git/" -> "https://github.com/octo/cat"; "https://GitLab.com/Octo/Sub/Cat.git" -> "https://gitlab.com/Octo/Sub/Cat";
    # nil when it is not a repository URL.
    def self.normalize(value)
      text = value.to_s.strip
      return if text.empty? || text.length > MAX_LENGTH

      match = PATTERN.match(text.downcase)
      return "https://github.com/#{match[:owner]}/#{match[:repo]}" if match && !match[:repo].match?(/\A\.+\z/)

      other_host(text)
    end

    # True only when both are repo URLs that normalise to the same repo.
    def self.same?(first, second)
      normalized = normalize(first)
      normalized.present? && normalized == normalize(second)
    end

    # True when the (normalised) URL is a github.com repository.
    def self.github?(value) = PATTERN.match?(normalize(value).to_s)

    # "GitHub" for a GitHub link, "Code" for anything else: what a link to the repository is called where the word GitHub would be wrong.
    def self.label(value) = github?(value) ? "GitHub" : "Code"

    def self.other_host(text)
      rest = text[%r{\Ahttps://(.+)\z}i, 1]
      return unless rest

      host, path = rest.split("/", 2)
      host = host.to_s.downcase
      return if path.nil? || !host.match?(HOST) || host == "github.com" || host.end_with?(".github.com") || host.split(".").last.match?(/\A\d+\z/)

      segments = path.sub(%r{/+\z}, "").delete_suffix(".git").split("/", -1)
      return unless SEGMENTS.cover?(segments.size) && segments.all? { |segment| segment.match?(SEGMENT) && segment != "-" && !segment.match?(/\A\.+\z/) }

      "https://#{host}/#{segments.join('/')}"
    end
    private_class_method :other_host
  end
end
