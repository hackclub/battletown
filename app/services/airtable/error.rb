module Airtable
  # What went wrong in a call to Airtable, as a short code and a fact about what Airtable may have done. Never a request body, a header, a
  # field value or Airtable's own message (those can carry a teen's email or words, and a header carries the token), so an error is safe to
  # log, store (`code`) and show to staff.
  #
  # `ambiguous?` is the one fact the push cares about: true when the request may have reached Airtable and been acted on, so a plain retry
  # could create a second row. False when we know nothing was created (we never connected, or Airtable said no).
  class Error < StandardError
    CODE_FORMAT = /\A[a-z0-9_]{1,40}\z/

    attr_reader :code, :status, :retry_after

    def initialize(code, status: nil, retry_after: nil, ambiguous: false)
      raise ArgumentError, "error code #{code.inspect} must be a short snake_case code" unless code.to_s.match?(CODE_FORMAT)

      @code = code.to_s
      @status = status
      @retry_after = retry_after
      @ambiguous = ambiguous
      super("Airtable #{@code}#{" (#{status})" if status}")
    end

    def ambiguous? = @ambiguous

    # No token in the environment: nothing was sent.
    class NoToken < Error
      def initialize = super("no_token")
    end

    # 401 or 403: the token is wrong, expired or lacks a scope or the base.
    class Unauthorized < Error
      def initialize(status) = super("unauthorized", status: status)
    end

    # 404: the base or table is not there (or not visible to this token).
    class NotFound < Error
      def initialize = super("not_found", status: 404)
    end

    # 422 (and any other 4xx we did not expect): Airtable refused this request as a whole and created nothing. `code` is one of
    # unknown_field (the table changed under us), invalid_value (a value it will not take) or invalid_request.
    class InvalidRequest < Error
      def initialize(code, status) = super(code, status: status)

      def unknown_field? = code == "unknown_field"
    end

    # 429: slow down. `retry_after` is the seconds Airtable asked for, when it said.
    class RateLimited < Error
      def initialize(retry_after) = super("rate_limited", status: 429, retry_after: retry_after)
    end

    # 5xx, or a 200 whose body we cannot read: Airtable may or may not have acted.
    class ServerError < Error
      def initialize(code: "server_error", status: nil) = super(code, status: status, ambiguous: true)
    end

    # The request was sent and no answer came (a read timeout, a reset): it may have landed.
    class Timeout < Error
      def initialize = super("timeout", ambiguous: true)
    end

    # We never got a connection (refused, no such host, a connect timeout, a failed handshake): nothing was sent.
    class ConnectionFailed < Error
      def initialize = super("connection_failed")
    end
  end
end
