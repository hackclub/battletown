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

    def get(path, token: ENV["GITHUB_TOKEN"], user_agent: "battletown-review", quick: false, accept: "application/vnd.github+json")
      uri = URI("#{BASE}#{path}")
      request = Net::HTTP::Get.new(uri)
      request["Accept"] = accept
      request["User-Agent"] = user_agent
      request["Authorization"] = "Bearer #{token}" if token.present?
      timeouts = quick ? QUICK_TIMEOUTS : TIMEOUTS
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: timeouts[:open], read_timeout: timeouts[:read]) { |connection| connection.request(request) }
      return [ nil, nil ] if rate_limited?(response)

      [ response.code.to_i, response.body ]
    rescue StandardError
      [ nil, nil ]
    end

    # 429, or 403 with no requests left (GitHub's primary limit) or a Retry-After (its secondary limit). A used-up allowance is "no answer" (like a timeout),
    # never a 403 that a check could read as a failure.
    def rate_limited?(response)
      code = response.code.to_i
      code == 429 || (code == 403 && (response["x-ratelimit-remaining"].to_s.strip == "0" || response["retry-after"].present?))
    end
  end
end
