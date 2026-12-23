require "net/http"

module Github
  # The one place that talks to GitHub's REST API (the review page's repo activity and the dashboard's commit mark both use it). Returns
  # [status code, body], or [nil, nil] on any network problem. Never raises. Without a token it is the public API (60 requests an hour per server).
  #
  # `quick: true` is for the dashboard's own render: a page must never wait on GitHub, so it gives up after 1 second to connect and 1.5 seconds to read
  # (the answer is then an :error, cached for the minute like any other). The poll, "Check again" and the repository save keep the normal timeouts.
  module Api
    BASE = "https://api.github.com".freeze
    TIMEOUTS = { open: 3, read: 5 }.freeze
    QUICK_TIMEOUTS = { open: 1, read: 1.5 }.freeze

    module_function

    # A repository that was renamed or moved answers 301 with its new address (found 2026-12-21: ship 50's repository was one, so every repository check on it read
    # "unchecked"). Up to MAX_REDIRECTS hops are followed, and only to api.github.com itself.
    MAX_REDIRECTS = 2

    def get(path, token: ENV["GITHUB_TOKEN"], user_agent: "battletown-review", quick: false, accept: "application/vnd.github+json", redirects: MAX_REDIRECTS)
      uri = URI("#{BASE}#{path}")
      request = Net::HTTP::Get.new(uri)
      request["Accept"] = accept
      request["User-Agent"] = user_agent
      request["Authorization"] = "Bearer #{token}" if token.present?
      timeouts = quick ? QUICK_TIMEOUTS : TIMEOUTS
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: timeouts[:open], read_timeout: timeouts[:read]) { |connection| connection.request(request) }
      return [ nil, nil ] if rate_limited?(response)

      if [ 301, 302, 307, 308 ].include?(response.code.to_i) && redirects.positive?
        target = URI.join(uri, response["location"].to_s) rescue nil
        if target && target.host == "api.github.com"
          return get("#{target.path}#{"?#{target.query}" if target.query}", token: token, user_agent: user_agent, quick: quick, accept: accept, redirects: redirects - 1)
        end
      end

      [ response.code.to_i, response.body ]
    rescue StandardError
      [ nil, nil ]
    end

    # Takes back the player's authorization of the Battletown OAuth app at GitHub (DELETE /applications/{client_id}/grant, signed with the app's own id and
    # secret), so the stored token stops working. Best effort: true when GitHub answered 204, false for anything else (no app set up, a network problem, a token
    # GitHub already forgot). Never raises.
    def revoke_grant(token:)
      return false unless Config.configured? && token.present?

      uri = URI("#{BASE}/applications/#{Config.client_id}/grant")
      request = Net::HTTP::Delete.new(uri)
      request["Accept"] = "application/vnd.github+json"
      request["User-Agent"] = "battletown-disconnect"
      request.basic_auth(Config.client_id, Config.client_secret)
      request["Content-Type"] = "application/json"
      request.body = JSON.generate(access_token: token)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: TIMEOUTS[:open], read_timeout: TIMEOUTS[:read]) { |connection| connection.request(request) }
      response.code.to_i == 204
    rescue StandardError
      false
    end

    # 429, or 403 with no requests left (GitHub's primary limit) or a Retry-After (its secondary limit). A used-up allowance is "no answer" (like a timeout),
    # never a 403 that a check could read as a failure.
    def rate_limited?(response)
      code = response.code.to_i
      code == 429 || (code == 403 && (response["x-ratelimit-remaining"].to_s.strip == "0" || response["retry-after"].present?))
    end
  end
end
