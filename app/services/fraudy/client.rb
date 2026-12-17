require "net/http"

# The HTTP side of Fraudy (see app/services/fraudy.rb): POST /api/v1/check-fraud. Plain Net::HTTP, never raises, a Result for every outcome.
module Fraudy
  module Client
    PREDICTIONS = %w[definitely suspicious maybe most_likely_not].freeze
    TIMEOUTS = { open: 5, read: 240 }.freeze # a big project can take a couple of minutes
    MESSAGE_MAX = 200
    BUSY = "Fraudy is busy or down. Try again in a minute.".freeze
    FALLBACK = {
      "invalid_request" => "Fraudy did not understand the request.",
      "not_github" => "The repository is not on GitHub, and Fraudy only checks GitHub repositories.",
      "repo_mismatch" => "Fraudy already has a different repository for this project.",
      "unauthorized" => "Fraudy refused the token.",
      "forbidden" => "Fraudy does not allow this token to check that.",
      "not_found" => "Fraudy does not know this Hackatime user.",
      "too_much_history" => "This project has too much history for Fraudy to check."
    }.freeze

    module_function

    # `github_repo` is required by Fraudy (a call without it is a 400 invalid_request) and is always sent, in its canonical form when it has one. `http` is a callable
    # (uri, headers:, body:) -> [status, body], [nil, nil] when nothing answered; tests pass their own.
    def check_fraud(hackatime_id:, project:, github_repo:, http: method(:post))
      body = { hackatime_id: Integer(hackatime_id.to_s, 10), project: project.to_s }
      body[:github_repo] = Projects::RepoUrl.normalize(github_repo) || github_repo.to_s
      headers = { "Authorization" => "Bearer #{Fraudy.token}", "Content-Type" => "application/json", "Accept" => "application/json" }
      code, text = http.call(URI("#{Fraudy.base_url}/api/v1/check-fraud"), headers: headers, body: JSON.generate(body))
      interpret(code, text)
    rescue StandardError
      Result.error("unavailable", BUSY)
    end

    def post(uri, headers:, body:)
      request = Net::HTTP::Post.new(uri)
      headers.each { |name, value| request[name] = value }
      request.body = body
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: TIMEOUTS[:open], read_timeout: TIMEOUTS[:read]) { |connection| connection.request(request) }
      [ response.code.to_i, response.body ]
    rescue StandardError
      [ nil, nil ]
    end

    def interpret(code, text)
      return Result.error("unavailable", BUSY) if code.nil? || code >= 500 || code == 429

      data = JSON.parse(text.to_s)
      return Result.error("unavailable", BUSY) unless data.is_a?(Hash)
      return failure(code, data) unless code == 200

      state = data["status"]
      return Result.error("unavailable", BUSY) unless %w[scored no_heartbeats].include?(state)

      prediction = PREDICTIONS.include?(data["prediction"]) ? data["prediction"] : nil
      Result.new(state: state, prediction: prediction, human_seconds: seconds(data["human_seconds"]), ai_seconds: seconds(data["ai_seconds"]),
                 recommended_deflation_seconds: seconds(data["recommended_deflation_seconds"]), recommended_total_seconds: seconds(data["recommended_total_seconds"]),
                 code: nil, message: nil)
    rescue JSON::ParserError
      Result.error("unavailable", BUSY)
    end

    # A 4xx: Fraudy's own code and, when it has one, its message (cut short, and never the token).
    def failure(code, data)
      error = data["error"].is_a?(Hash) ? data["error"] : {}
      name = error["code"].to_s.gsub(/[^a-z_]/, "").first(40).presence || "error_#{code}"
      message = error["message"].to_s.dup.force_encoding(Encoding::UTF_8).scrub.squish
      message = message.gsub(Fraudy.token, "[token]") if Fraudy.token.present?
      message = message.truncate(MESSAGE_MAX).presence || FALLBACK[name] || "Fraudy answered with an error (#{code})."
      Result.error(name, message)
    end

    def seconds(value) = value.is_a?(Numeric) ? value.round : nil
  end
end
