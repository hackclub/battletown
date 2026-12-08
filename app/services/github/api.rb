require "net/http"

module Github
  # The one place that talks to GitHub's REST API (the review page's repo activity and the dashboard's commit mark both use it). Returns
  # [status code, body], or [nil, nil] on any network problem. Never raises. Without a token it is the public API (60 requests an hour per server).
  module Api
    BASE = "https://api.github.com".freeze

    module_function

    def get(path, token: ENV["GITHUB_TOKEN"], user_agent: "battletown-review")
      uri = URI("#{BASE}#{path}")
      request = Net::HTTP::Get.new(uri)
      request["Accept"] = "application/vnd.github+json"
      request["User-Agent"] = user_agent
      request["Authorization"] = "Bearer #{token}" if token.present?
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5) { |connection| connection.request(request) }
      [ response.code.to_i, response.body ]
    rescue StandardError
      [ nil, nil ]
    end
  end
end
