module Ships
  # The repository's README as safe HTML for the review page's README check: GitHub renders it (its own markdown flavor, the way the repo page shows it),
  # and the result is cut down to a short list of tags and attributes, with every link opened in a new tab and relative links and pictures pointed at
  # the repository. Good answers are cached for ten minutes per ship and format. Never raises: { status: "unknown" } when GitHub would not say.
  #
  #   call(ship)                  the review page's README: status and `html`
  #   call(ship, format: :text)   the README's own markdown text for the admin MCP's get_ship, so a pre-review can read it: status, `text` (cut to MAX_CHARS),
  #                               `truncated`, `bytes` (the full length). A status other than "ok" also carries `error`, a sentence saying why.
  #   status  "ok", "missing" (no README, or a private repository), "unsupported" (not a GitHub repository), "unknown" (GitHub did not answer; never cached)
  module Readme
    TTL = 10.minutes
    MAX_BYTES = 300_000
    MAX_CHARS = 20_000
    ACCEPT = { html: "application/vnd.github.html+json", text: "application/vnd.github.raw+json" }.freeze
    WHY = {
      "missing" => "The repository has no README (GitHub says 404; the repository may also be private or gone).",
      "unsupported" => "The repository is not on GitHub, so the README was not fetched; open the link and read it yourself.",
      "unknown" => "GitHub would not return the README (no answer, timed out or rate limited). Try again shortly."
    }.freeze
    TAGS = %w[h1 h2 h3 h4 h5 h6 p a ul ol li pre code blockquote table thead tbody tr th td img br hr em strong b i del kbd sup sub details summary div span].freeze
    ATTRIBUTES = %w[href src alt title width height colspan rowspan].freeze

    module_function

    def call(ship, format: :html, http: Github::Api.method(:get))
      key = "ship-readme/#{format}/#{ship.id}/#{ship.repo_url}"
      Rails.cache.read(key) || build(ship, format, http).tap { |result| Rails.cache.write(key, result, expires_in: TTL) unless result[:status] == "unknown" }
    end

    def build(ship, format, http)
      match = Projects::RepoUrl::PATTERN.match(Projects::RepoUrl.normalize(ship.repo_url).to_s)
      return failed("unsupported", format) unless match

      code, body = http.call("/repos/#{match[:owner]}/#{match[:repo]}/readme", accept: ACCEPT.fetch(format))
      return failed("missing", format) if code == 404
      return failed("unknown", format) unless code == 200

      text = body.to_s.dup.force_encoding(Encoding::UTF_8).scrub
      return { status: "ok", html: clean(text.first(MAX_BYTES), match) } if format == :html

      { status: "ok", text: text.first(MAX_BYTES).first(MAX_CHARS), truncated: text.length > MAX_CHARS || body.to_s.bytesize > MAX_BYTES, bytes: body.to_s.bytesize }
    end

    def failed(status, format) = format == :text ? { status: status, error: WHY.fetch(status) } : { status: status }

    def clean(html, match)
      safe = Rails::HTML5::SafeListSanitizer.new.sanitize(html, tags: TAGS, attributes: ATTRIBUTES)
      page = "https://github.com/#{match[:owner]}/#{match[:repo]}/blob/HEAD/"
      raw = "https://raw.githubusercontent.com/#{match[:owner]}/#{match[:repo]}/HEAD/"
      fragment = Nokogiri::HTML5.fragment(safe)
      fragment.css("a").each do |link|
        href = link["href"].to_s
        if href.start_with?("#") || href.blank? then link.remove_attribute("href")
        else
          link["href"] = absolute(href, page)
          link["target"] = "_blank"
          link["rel"] = "noopener noreferrer"
        end
      end
      fragment.css("img").each do |image|
        image["src"] = absolute(image["src"].to_s, raw)
        image["loading"] = "lazy"
      end
      fragment.to_html
    end

    # An address with https only (a javascript: or data: link is dropped); a relative one is read against the repository.
    def absolute(url, base)
      resolved = URI.join(base, url).to_s
      resolved.start_with?("https://", "http://") ? resolved : ""
    rescue URI::Error
      ""
    end
  end
end
