module Ships
  # The repository's README as plain text (its markdown source, exactly as written) for the admin MCP's get_ship, so a pre-review can READ it instead of
  # judging it by its size. The same GitHub call, timeouts and ten-minute cache as the review page's inline README (Ships::Readme, PR "show the README inline",
  # which renders HTML for people); this one asks GitHub for the raw text. Never raises, never guesses:
  #
  #   { text:, truncated:, bytes: }   the README (cut to MAX_CHARS, `truncated` says so; `bytes` is the full length)
  #   { error: "<why>" }              no README, a repository that is not on GitHub, or GitHub would not answer
  module ReadmeText
    TTL = 10.minutes
    MAX_CHARS = 20_000
    MAX_BYTES = 300_000

    module_function

    def call(ship, http: Github::Api.method(:get))
      Rails.cache.fetch("ship-readme-text/#{ship.id}/#{ship.repo_url}", expires_in: TTL, skip_nil: true) { build(ship, http) }
    end

    def build(ship, http)
      url = Projects::RepoUrl.normalize(ship.repo_url)
      return { error: "No repository link on this ship." } if url.blank?

      match = Projects::RepoUrl::PATTERN.match(url.to_s)
      return { error: "The repository is not on GitHub, so the README was not fetched; open #{ship.repo_url} to read it." } unless match

      code, body = http.call("/repos/#{match[:owner]}/#{match[:repo]}/readme", accept: "application/vnd.github.raw+json")
      return { error: "The repository has no README (GitHub says 404; the repository may also be private or gone)." } if code == 404
      return { error: "GitHub would not return the README (#{code ? "status #{code}" : 'no answer, timed out or rate limited'}). Try again shortly." } unless code == 200

      text = body.to_s.first(MAX_BYTES).dup.force_encoding(Encoding::UTF_8).scrub
      { text: text.first(MAX_CHARS), truncated: text.length > MAX_CHARS || body.to_s.bytesize > MAX_BYTES, bytes: body.to_s.bytesize }
    end
  end
end
