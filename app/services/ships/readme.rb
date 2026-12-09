module Ships
  # The repository's README as safe HTML for the review page's README check: GitHub renders it (its own markdown flavor, the way the repo page shows it),
  # and the result is cut down to a short list of tags and attributes, with every link opened in a new tab and relative links and pictures pointed at
  # the repository. Good answers are cached for ten minutes per ship. Never raises: { status: "unknown" } when GitHub would not say.
  #
  #   status  "ok" (html), "missing" (no README, or a private repository), "unsupported" (not a GitHub repository), "unknown" (GitHub did not answer; never cached)
  module Readme
    TTL = 10.minutes
    MAX_BYTES = 300_000
    TAGS = %w[h1 h2 h3 h4 h5 h6 p a ul ol li pre code blockquote table thead tbody tr th td img br hr em strong b i del kbd sup sub details summary div span].freeze
    ATTRIBUTES = %w[href src alt title width height colspan rowspan].freeze

    module_function

    def call(ship, http: Github::Api.method(:get))
      key = "ship-readme/#{ship.id}/#{ship.repo_url}"
      Rails.cache.read(key) || build(ship, http).tap { |result| Rails.cache.write(key, result, expires_in: TTL) unless result[:status] == "unknown" }
    end

    def build(ship, http)
      match = Projects::RepoUrl::PATTERN.match(Projects::RepoUrl.normalize(ship.repo_url).to_s)
      return { status: "unsupported" } unless match

      code, body = http.call("/repos/#{match[:owner]}/#{match[:repo]}/readme", accept: "application/vnd.github.html+json")
      return { status: "missing" } if code == 404
      return { status: "unknown" } unless code == 200

      { status: "ok", html: clean(body.to_s.dup.force_encoding(Encoding::UTF_8).scrub.first(MAX_BYTES), match) }
    end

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
