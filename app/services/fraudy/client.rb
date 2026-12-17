require "net/http"

# The HTTP side of Fraudy (see app/services/fraudy.rb): POST /api/v1/check-fraud. Plain Net::HTTP, never raises, a Result for every outcome.
module Fraudy
  module Client
    PREDICTIONS = %w[definitely suspicious maybe most_likely_not].freeze
    TIMEOUTS = { open: 5, read: 240 }.freeze # a big project can take a couple of minutes
    MESSAGE_MAX = 200
    BUSY = "Fraudy is busy or down. Try again in a minute.".freeze
    # What the reviewer reads for each error Fraudy documents. Fraudy's own messages are written for API callers ("github_repo doesn't match..."), so they
    # are shown only for a code this list does not know.
    PLAIN = {
      "invalid_request" => "Fraudy did not understand the request.",
      "not_github" => "The repository is not on GitHub, and Fraudy only checks GitHub repositories.",
      "repo_mismatch" => "Fraudy has a different repository on file for this project, so it can't check this link.",
      "unauthorized" => "Fraudy refused Battletown's key.",
      "forbidden" => "Battletown's Fraudy key is not allowed to run this check.",
      "not_found" => "Fraudy does not know this Hackatime user.",
      "too_much_history" => "This project has too much history for Fraudy to check."
    }.freeze

    module_function

    # `github_repo` is required by Fraudy (a call without it is a 400 invalid_request) and is always sent, in its canonical form when it has one. `http` is a callable
    # (uri, headers:, body:) -> [status, body], [nil, nil] when nothing answered; tests pass their own.
    def check_fraud(hackatime_id:, project:, github_repo:, http: method(:post))
      body = { hackatime_id: Integer(hackatime_id.to_s, 10), project: project.to_s }
      body[:github_repo] = repo_for_fraudy(github_repo)
      headers = { "Authorization" => "Bearer #{Fraudy.token}", "Content-Type" => "application/json", "Accept" => "application/json" }
      code, text = http.call(URI("#{Fraudy.base_url}/api/v1/check-fraud"), headers: headers, body: JSON.generate(body))
      interpret(code, text)
    rescue StandardError
      Result.error("unavailable", BUSY)
    end

    CASED_GITHUB = Regexp.new(Projects::RepoUrl::PATTERN.source, Regexp::IGNORECASE)

    # Fraudy compares the repository case-sensitively, so a valid GitHub URL keeps the case it came in: scheme, "www.", ".git" and trailing slashes are still
    # tidied ("HTTP://www.GitHub.com/Octo/Cat.git/" -> "https://github.com/Octo/Cat"), but the owner and repo letters are sent as given. Anything else is as
    # before: its normalized form, or the text itself when it is no repository URL.
    def repo_for_fraudy(value)
      normalized = Projects::RepoUrl.normalize(value)
      match = CASED_GITHUB.match(value.to_s.strip) if normalized && Projects::RepoUrl.github?(normalized)
      match ? "https://github.com/#{match[:owner]}/#{match[:repo]}" : (normalized || value.to_s)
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

    # A 4xx: Fraudy's own code with plain words for the reviewer; for a code PLAIN does not know, Fraudy's message (cut short, and never the token).
    def failure(code, data)
      error = data["error"].is_a?(Hash) ? data["error"] : {}
      name = error["code"].to_s.gsub(/[^a-z_]/, "").first(40).presence || "error_#{code}"
      return Result.error(name, PLAIN[name]) if PLAIN.key?(name)

      message = error["message"].to_s.dup.force_encoding(Encoding::UTF_8).scrub.squish
      message = message.gsub(Fraudy.token, "[token]") if Fraudy.token.present?
      Result.error(name, message.truncate(MESSAGE_MAX).presence || "Fraudy answered with an error (#{code}).")
    end

    def seconds(value) = value.is_a?(Numeric) ? value.round : nil
  end
end
