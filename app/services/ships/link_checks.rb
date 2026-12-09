require "net/http"
require "json"
require "base64"
require "resolv"
require "ipaddr"

module Ships
  # The ship form's automatic checks, run while the player fills in the two links (Savepoint's checker, cut to what Battletown needs): is the repository
  # public, does it have a README, does the README hold the playable link, does the playable link load, and were there commits since the last ship.
  # Guidance only: nothing here ever refuses a ship (Ships::Submit and the reviewer decide). Never raises.
  #
  # Every item is `state` "ok", "fail" or "unchecked". Only a DEFINITE answer fails: GitHub says 404 for the repository or its README, or the playable
  # link's host says 404, 410 or a server error, or its name does not exist. Anything that could not be asked (GitHub's 60 requests an hour without a token,
  # a timeout, a host that answers 403) is "unchecked": the form shows nothing for it and it never holds the player up. `blocker` says whether a failure
  # stops the form's Submit button (the repository, its README and the playable link do; the README's mention of the link and the commits only warn).
  #
  # The playable link is fetched by the SERVER on behalf of a player, so it is guarded: https only, no credentials in the address, no more than three
  # redirects, every address the name resolves to (at each hop) must be a public one, short timeouts, and the body is never read.
  #
  # Answers are cached by what they depend on for ten minutes (a failure for one minute, an unchecked one not at all), so typing in the field does not
  # spend GitHub's hourly allowance; the README is the exception while it lacks the link, so a player who fixes it and checks again passes at once.
  class LinkChecks
    Item = Data.define(:key, :state, :label, :fail_label, :blocker) do
      def as_json(*) = { key: key, state: state, label: label, fail_label: fail_label, blocker: blocker }
    end

    API = "https://api.github.com".freeze
    MAX_REDIRECTS = 3
    OK_TTL = 10.minutes
    FAIL_TTL = 1.minute

    # `github`: ->(path) { [status, body] } (RepoActivity.fetch by default). `probe`: ->(url) { :ok, :fail or :unchecked } (see #probe). Both replaceable in tests.
    # `since`: the moment the last ship's window closed (nil for a first ship): commits before it do not count.
    def self.call(repo_url:, demo_url:, since: nil, **options) = new(repo_url: repo_url, demo_url: demo_url, since: since, **options).items

    def initialize(repo_url:, demo_url:, since: nil, github: RepoActivity.method(:fetch), probe: method(:probe), cache: Rails.cache)
      @repo = Projects::RepoUrl.normalize(repo_url)
      @demo = demo_url.to_s.strip
      @since = since
      @github = github
      @probe = probe
      @cache = cache
    end

    def items
      group = repo_group
      loads = demo_item
      [ group[:repo], group[:readme], readme_link_item(group), loads, group[:commits] ].compact
    end

    # Does this README text hold the playable link? Anywhere in it counts, ignoring the scheme, the case of the host and a trailing slash.
    def self.mentions_link?(text, url)
      uri = URI.parse(url.to_s.strip.then { |value| value.match?(%r{\A[a-z][a-z0-9+.-]*://}i) ? value : "https://#{value}" })
      return false if uri.host.blank?

      port = ":#{uri.port}" if uri.port && uri.port != uri.default_port
      query = "\\?#{Regexp.escape(uri.query)}" if uri.query.present?
      text.to_s.match?(/(?i:#{Regexp.escape(uri.host)})#{port}#{Regexp.escape(uri.path.to_s.chomp('/'))}#{query}/)
    rescue URI::InvalidURIError
      false
    end

    # True for an address a visitor from the open internet could reach: not loopback, private, link-local, multicast, unspecified or carrier-grade space.
    def self.public_address?(ip)
      address = ip.is_a?(IPAddr) ? ip : IPAddr.new(ip.to_s)
      address = address.native if address.ipv6? && address.ipv4_mapped?
      !(address.loopback? || address.private? || address.link_local? || address.to_range.first.to_s == "0.0.0.0" ||
        (address.ipv4? && (IPAddr.new("100.64.0.0/10").include?(address) || IPAddr.new("224.0.0.0/4").include?(address) || IPAddr.new("240.0.0.0/4").include?(address))) ||
        (address.ipv6? && (IPAddr.new("ff00::/8").include?(address) || IPAddr.new("::/128").include?(address) || IPAddr.new("fc00::/7").include?(address))))
    rescue IPAddr::Error
      false
    end

    private

    def item(key, state, label, fail_label, blocker: false) = Item.new(key: key, state: state, label: label, fail_label: fail_label, blocker: blocker)

    # The repository's three items and its README text, asked once per repository.
    def repo_group
      return { repo: item("repo", "unchecked", "Your repository is public", "We can't open your repository. It may be private.", blocker: true) } if @repo.blank?

      return other_host_group unless Projects::RepoUrl.github?(@repo)

      key = [ "ship-link-checks", "repo", @repo, @since&.to_i ]
      cached = @cache.read(key)
      return refresh_readme(cached, key) if cached

      repo = repo_item
      readme = readme_item(repo)
      text = @readme_text
      store(key, { repo: repo, readme: readme, commits: commits_item(repo), text: text })
    end

    # A repository on another git host (GitLab, Codeberg, ...): GitHub is never asked, and nothing else can read it, so every repository item is "unchecked": the form
    # shows nothing for them and they never hold the player up. The reviewer opens the link themselves.
    def other_host_group
      { repo: item("repo", "unchecked", "Your repository is public", "We can't open your repository. It may be private.", blocker: true),
        readme: item("readme", "unchecked", "Your repository has a README", "We can't find a README in your repository.", blocker: true),
        commits: item("commits", "unchecked", @since ? "You made new commits since your last ship" : "Your repository has commits", "We can't see any commits in your repository.") }
    end

    # While the README lacks the link (or does not exist), the player is about to fix it: read it again instead of serving the cached answer.
    def refresh_readme(group, key)
      return group unless group[:repo].state == "ok" && (group[:readme].state == "fail" || (group[:readme].state == "ok" && @demo.present? && !self.class.mentions_link?(group[:text], @demo)))

      readme = readme_item(group[:repo])
      store(key, group.merge(readme: readme, text: @readme_text))
    end

    def store(key, value)
      states = value.values.grep(Item).map(&:state)
      ttl = if states.include?("unchecked") then nil
      elsif states.include?("fail") then FAIL_TTL
      else OK_TTL
      end
      @cache.write(key, value, expires_in: ttl) if ttl
      value
    end

    def path = "/repos/#{Projects::RepoUrl::PATTERN.match(@repo).then { |m| "#{m[:owner]}/#{m[:repo]}" }}"

    def repo_item
      label = "Your repository is public"
      fail_label = "We can't open your repository. It may be private."
      code, body = @github.call(path)
      return item("repo", "unchecked", label, fail_label, blocker: true) unless code
      return item("repo", "fail", label, fail_label, blocker: true) if code == 404
      return item("repo", "unchecked", label, fail_label, blocker: true) unless code == 200

      JSON.parse(body.to_s)["private"] == false ? item("repo", "ok", label, fail_label, blocker: true) : item("repo", "fail", label, fail_label, blocker: true)
    rescue JSON::ParserError
      item("repo", "unchecked", label, fail_label, blocker: true)
    end

    def readme_item(repo)
      label = "Your repository has a README"
      fail_label = "We can't find a README in your repository."
      return item("readme", "unchecked", label, fail_label, blocker: true) unless repo.state == "ok"

      code, body = @github.call("#{path}/readme")
      if code == 200
        @readme_text = decode_readme(body)
        item("readme", "ok", label, fail_label, blocker: true)
      elsif code == 404
        @readme_text = nil
        item("readme", "fail", label, fail_label, blocker: true)
      else
        item("readme", "unchecked", label, fail_label, blocker: true)
      end
    rescue JSON::ParserError
      item("readme", "unchecked", label, fail_label, blocker: true)
    end

    def decode_readme(body)
      data = JSON.parse(body.to_s)
      data["encoding"] == "base64" ? Base64.decode64(data["content"].to_s).force_encoding("UTF-8").scrub : data["content"].to_s
    end

    # Only a README that was read and lacks the link fails; one that could not be read says nothing.
    def readme_link_item(group)
      label = "Your README has your playable link"
      fail_label = "Your README doesn't have your playable link yet."
      readme = group[:readme]
      return nil if readme.nil? || @demo.blank? || !web_url?(@demo)
      return item("readme_link", "unchecked", label, fail_label) unless readme.state.in?(%w[ok fail])
      return item("readme_link", "fail", label, fail_label) if readme.state == "fail"

      self.class.mentions_link?(group[:text], @demo) ? item("readme_link", "ok", label, fail_label) : item("readme_link", "fail", label, fail_label)
    end

    def commits_item(repo)
      label = @since ? "You made new commits since your last ship" : "Your repository has commits"
      fail_label = @since ? "We can't see new commits since your last ship." : "We can't see any commits in your repository."
      return item("commits", "unchecked", label, fail_label) unless repo.state == "ok"

      query = @since ? "&since=#{@since.utc.iso8601}" : ""
      code, body = @github.call("#{path}/commits?per_page=1#{query}")
      return item("commits", "unchecked", label, fail_label) unless code == 200

      JSON.parse(body.to_s).is_a?(Array) && JSON.parse(body.to_s).any? ? item("commits", "ok", label, fail_label) : item("commits", "fail", label, fail_label)
    rescue JSON::ParserError
      item("commits", "unchecked", label, fail_label)
    end

    def demo_item
      label = "Your playable link loads"
      fail_label = "Your playable link doesn't open for us."
      return nil if @demo.blank? || !web_url?(@demo)

      key = [ "ship-link-checks", "demo", @demo ]
      cached = @cache.read(key)
      return cached if cached

      state = @probe.call(@demo).to_s
      store(key, { demo: item("loads", state, label, fail_label, blocker: true) })[:demo]
    end

    def web_url?(url) = url.match?(%r{\Ahttps://[^\s/.]+\.[^\s]{2,}\z}i)

    # :ok when the link answers with a page (2xx or 3xx), :fail when it answers 404, 410 or a server error, or its name does not exist, :unchecked otherwise.
    def probe(url)
      current = URI.parse(url)
      (MAX_REDIRECTS + 1).times do
        return :unchecked unless current.is_a?(URI::HTTPS) && current.host.present? && current.userinfo.nil?

        addresses = resolve(current.host)
        return :fail if addresses == :missing
        return :unchecked if addresses.empty? || addresses.any? { |address| !self.class.public_address?(address) }

        status, location = head(current, addresses.first)
        return :unchecked if status.nil?
        return :ok if (200..299).cover?(status)

        if (300..399).cover?(status) && location.present?
          current = URI.join(current, location)
          next
        end
        return (status == 404 || status == 410 || status >= 500) ? :fail : :unchecked
      end
      :unchecked
    rescue URI::Error
      :unchecked
    end

    # [ip strings], or :missing when the name does not exist.
    def resolve(host)
      return [ host ] if host.match?(/\A[\d.:]+\z|\A\[/) # a literal address: checked as it is
      Resolv.getaddresses(host).presence || :missing
    rescue Resolv::ResolvError
      :missing
    end

    # One HEAD (or GET when the host dislikes HEAD) to the address we checked, with the host's name for TLS and the Host header, so the name cannot
    # resolve to something else between the check and the request. [status, location] or nil.
    def head(uri, address)
      %i[head get].each do |verb|
        http = Net::HTTP.new(uri.host, uri.port)
        http.ipaddr = address if http.respond_to?(:ipaddr=)
        http.use_ssl = true
        http.open_timeout = 3
        http.read_timeout = 4
        request = verb == :head ? Net::HTTP::Head.new(uri) : Net::HTTP::Get.new(uri)
        request["User-Agent"] = "battletown-ship-check"
        status = nil
        location = nil
        http.request(request) do |response|
          status = response.code.to_i
          location = response["location"]
          # the body is never read: leaving the block closes the connection
        end
        return [ status, location ] unless verb == :head && status.in?([ 403, 405, 501 ])
      end
      nil
    rescue StandardError
      nil
    end
  end
end
