# Fraudy is Hack Club's Fraud Squad (https://fraudy.hackclub.com): given a Hackatime user, one of their Hackatime projects and its GitHub repository it
# says how unusual that project's heartbeats are, in four tiers, and how many hours it would count. This is the one place that talks to it.
#
# Never raises: every answer is a Result, whose state is "scored", "no_heartbeats" or "error". An error carries Fraudy's `code` and a short `message` for the
# reviewer. The token (ENV["FRAUDY_TOKEN"]) goes only in the Authorization header: it is not logged, cached, returned or put in a message.
# ENV["FRAUDY_URL"] (default https://fraudy.hackclub.com) is for a local preview against a fake server.
module Fraudy
  DEFAULT_URL = "https://fraudy.hackclub.com".freeze

  module_function

  # True when a token is set: without one nothing calls Fraudy and the review page shows nothing of it.
  def configured? = token.present?

  def token = ENV["FRAUDY_TOKEN"].to_s.strip

  def base_url = ENV["FRAUDY_URL"].to_s.strip.chomp("/").presence || DEFAULT_URL

  # Fraudy's own page for a person and one of their projects (the exact Hackatime project name).
  def url_for(hackatime_id, project) = "#{base_url}/?u=#{ERB::Util.url_encode(hackatime_id.to_s)}&project=#{ERB::Util.url_encode(project.to_s)}"

  # state: "scored" | "no_heartbeats" | "error". prediction: "definitely" | "suspicious" | "maybe" | "most_likely_not" | nil. The seconds are Hackatime's own totals
  # (human, AI) and Fraudy's recommendation (the total it would count, and how much less that is than the raw total). code and message: errors only.
  Result = Data.define(:state, :prediction, :human_seconds, :ai_seconds, :recommended_deflation_seconds, :recommended_total_seconds, :code, :message) do
    def self.error(code, message) = new(state: "error", prediction: nil, human_seconds: nil, ai_seconds: nil, recommended_deflation_seconds: nil, recommended_total_seconds: nil, code: code, message: message)

    def error? = state == "error"

    # The plain hash kept in the cache.
    def to_cache = to_h.transform_keys(&:to_s)

    def self.from_cache(hash)
      return unless hash.is_a?(Hash)

      new(**members.to_h { |member| [ member, hash[member.to_s] ] })
    end
  end
end
